# Branch stock transfers

Stock moves between two branches of the same business in two steps:

1. **Dispatch.** The sending branch approves a request. Its stock goes down
   at once, and RRA gets a `13` (outgoing stock movement).
2. **Receive.** The goods are now *in transit*. When they arrive, the
   requesting branch opens the request under Orders → **To receive** on a
   computer or tablet (Needs you on a phone; it is also under Outgoing), taps
   **Receive**, and enters how many of each item arrived. Only that quantity
   goes into its stock and into RRA as a `04` (incoming stock movement).
   Anything sent but not received is recorded as **lost in transit**. The
   sender's stock is not given back.

A transfer is never a sale. Nothing calls `saveSales`, so there is no receipt
and no invoice number.

## Where it starts

- **Orders (request).** The requester orders from a branch on the Ordering
  screen. That creates a `stock_requests` document with `mainBranchId` = the
  sender and `subBranchId` = the requester, status `pending`. The sender
  approves it from Orders → Incoming (one request, or several with Bulk
  Approve). Bulk Approve runs the same approval.
- **Request stock (phone).** Orders → *Request stock*: pick the branch, add
  products from its catalogue (`productFromSupplier`, with its stock on hand)
  with steppers, review, add a note, send. `RequestStockDraft.send` builds the
  lines in memory (the supplier's variant ids, nothing approved) and calls the
  same `createStockRequest`; it does not use the POS ordering cart. The sent
  request shows under Waiting, and for the sender under Needs you → To approve.
- **POS transfer (push).** Desktop `QuickSellingView` or mobile
  `mpos_branch_transfer`: `BranchTransferService.confirmBranchTransfer` creates
  the request and dispatches it straight away. The receiver still confirms
  receipt.

## The `stock_requests` document

Each branch writes only its own fields, so the two never overwrite each other:

| Field | Written by | Meaning |
|---|---|---|
| `transactionItems[].quantityApproved` | sender | Total sent so far (added to on each dispatch, never overwritten) |
| `receiptRequired` | sender | Set before the first stock moves. Requests without it were approved before the receive step existed: their receiver was credited at approval, and they can never be received again |
| `destVariants` | sender | `{lineId: receiver's variantId}`. Prepared at dispatch on the sender's device, because the receiver's device may not have the sender's variants |
| `rraOutLegs` | sender | RRA `13` movements |
| `rc_<claimId>` | receiver | One field per line per Receive (`TransferReceiptClaim`): `received`, `lost`, the device, the batch, and its progress (`credited`, `stockId`, `linked`, `voided`, `rraSettled`). Summed per line into `receipts`, which is never stored |
| `receivedAt`, `receivedBy`, `customerReceivedOrder` | receiver | Set on Receive |
| `rraInLegs` | receiver | RRA `04` movements |

In transit, per line: `quantityApproved − received − lost`
(`transferOutstanding` in `flipper_models/lib/sync/utils/stock_transfer_state.dart`).

**Statuses.**
- `pending` → `partiallyApproved` / `approved` on dispatch.
- `fulfilled` once every line is fully sent and every sent unit is received or
  lost.
- "In transit" is worked out from the fields above; it is never stored.
- The requester's Pending filter also lists in-transit requests, and the
  sender's lists partly approved ones.

## RRA legs

Each side posts its own leg, and only when **its own** branch is on EBM
(`branchRequiresTransferRra` = `Ebm.isEbmOn`). Code:
`flipper_models/lib/sync/utils/branch_transfer_rra.dart`.

**Out leg** (sender):
- `saveStockItems` with `sarTyCd 13` under the sender's `bhfId`.
- `custTin` is the business's own TIN. `custBhfId` is the receiver's `bhfId`,
  sent even when the receiver is off EBM: RRA rejects a `13` without it
  (`910 <custBhfId> : required`). A receiver with no branch code at all fails
  the leg before it is posted; it keeps its SAR and retries once the code is set.
- Then `saveStockMaster` with the sender's on-hand quantity.

**In leg** (receiver):
- `saveStockItems` with `sarTyCd 04` under the receiver's `bhfId`, for the
  quantity received.
- `orgSarNo` is the SAR number of the out leg that sent those lines.
- Then `saveStockMaster` with the receiver's on-hand quantity.
- **Item registration first.** Before the `04`, each item not yet registered
  at the receiver (no `itemCd`, or not `ebmSynced` under the receiver's TIN and
  `bhfId`) is sent with `saveItems` under the receiver's own identity, and the
  variant is saved so a retry skips it (`registerTransferVariantAtBranch`).
- **Sender not on EBM** (another business, or a branch RRA does not know): no
  `13` exists, so the receiver posts the same `04` with `orgSarNo` 0 and no
  `custBhfId`. To RRA the stock simply arrives from a non-EBM source.
- **Receiver not on EBM**: no `04`. The in leg (`in_<batch>`) is saved once
  as `dropped`, with no SAR number and no lines, so the receipt sweep stops
  asking each time Orders opens. Goods received while the branch was off EBM
  are never posted later, even if it goes on EBM. If the EBM row has not
  reached the device yet, nothing is saved and the next sweep asks again.
  "Off" is confirmed with one server read before the drop (the local row
  may be stale); a failed or slow read drops nothing.

**Retries.**
- The SAR number is reserved and the leg saved as `pending` **before** it is
  posted.
- A failed leg keeps its SAR number and is re-sent by
  `retryPendingTransferLegs`. That runs, without being awaited, when Orders
  opens, and from **Retry EBM sync** on the request.
- Out legs are retried by the sender, in legs by the receiver.

## Receiving: crashes and two phones

Code: `flipper_dashboard/lib/stock_transfer_receive_logic.dart`. Each step
saves its own progress on the claim, so a crash at any point is finished by the
sweep that runs when Orders opens (`finishTransferReceipts`), and nothing runs
twice:

1. The claim is saved before any stock moves.
2. The units go in with one counter increment. In the same moment the claim is
   saved `credited` with its `stockId`, before anything else can fail. If that
   save fails, the app remembers the claim as landed, and a retry or the sweep
   only saves it again, never adding the units twice. (The one window left is
   the app being killed between the increment and that save.)
3. The receiving variant is pointed at that stock (`linked`). This moves no
   units; if it fails, the sweep does it again.
4. The `04` (`in_<batch>`) is opened and posted.

The logic reads its store once, before its first await: a Receive keeps
writing after its row leaves the Orders list, when the widget's `ref` can no
longer be read.

**Two phones, same units.** Ditto has no cross-device lock, so two phones at
the receiving branch that are out of sync can both receive the same transfer.
Their claims merge rather than overwrite. Once synced, the phone whose claim
came second (by time, then id) takes its own back:

- The units come out, and the claim is saved `voided` straight after, so the
  debit never runs twice.
- RRA is settled as its own step (`rraSettled`). If that phone's `04` has not
  reached RRA, the line is taken out of it (`trimUnpostedTransferLeg`), and a
  leg left empty is `dropped`; its SAR number is never used. If the `04` has
  reached RRA, a `16` (`rev_<claim>`) goes out with `orgSarNo` = the `04`'s
  SAR. If the `04` is being posted right now, the next sweep decides.

**Until then the stock is overstated.** The second phone takes its duplicate
back only when it next opens Orders. Until it does, the receiving branch shows
the duplicated units as on hand, and they can be sold.

**Not confirmed with RRA:** whether VSDC accepts `custBhfId` on a `16`
(it is sent as on a `13`, naming the sending branch). The `16` is only used for this rare
case; if RRA rejects it, the leg stays `failed` and is retried.

## Driver handover

The sender can name a **driver** (a staff member with the Driver permission, or
the Driver user type) in the Send sheet when approving or doing a POS transfer.
Code: `flipper_models/lib/sync/utils/transfer_handover.dart`, screens in
`flipper_dashboard/lib/features/transfer_handover/`.

- **Dispatch** writes `driverUserId`, `driverName`, `driverAssignedAt` and a
  random `handoverSecret` (sender-owned).
- **Driver's phone** (Deliveries tile): *Start delivery* writes `pickedUpAt`;
  *Hand over* shows a QR (`flipper-handover:v1:<requestId>:<driverUserId>:<code>`)
  and the same 6 digits. The code is a TOTP (HMAC-SHA256, 30 s steps) of the
  secret, so both phones derive it with no network.
- **Receiver's phone**: when a driver is assigned, Receive starts with *Scan the
  driver's code* (or type the 6 digits); up to two steps (60 s) of clock skew
  either way is accepted.
  `receiveTransfer` refuses to count without it (`HandoverRequiredException`).
  A business admin, or Admin level on Orders or Inventory, can skip it with a
  reason; the skip is recorded (`handoverOverrideBy`, `handoverOverrideReason`).
- A verified handover writes `handoverAt`, `handoverMethod` (`qr`, `code`,
  `nfc`) and `handedOverBy` (receiver-owned), with the first receipt
  claim. The driver's screen sees `handoverAt` arrive (cloud or Ditto phone to
  phone) and writes `driverConfirmedAt` and the legacy
  `driverRequestDeliveryConfirmation` (driver-owned).
- The driver's list reads `stock_requests WHERE driverUserId = :me` from any
  branch. Whether Ditto lets a driver read a branch they are not signed into
  depends on the server's permission rules (not in this repo); check that on a
  real device first.
- What it proves: the driver's phone was at the handover, or its code was
  relayed to the receiver soon after. The receiver accepts the current code and
  the two before it (clock skew), so a relayed code passes for up to about 90
  seconds after it first showed; a 30-second rotation is not a 30-second relay
  limit. It is a delivery record, not a fraud control.
- Reassigning: each dispatch with a driver stamps `driverAssignedAt` (in the
  same write as `receiptRequired`, before any line's `quantityApproved`, so no
  unit is receivable without that driver's handover). A handover, receipt or
  pickup from before it belongs to the earlier dispatch: the new driver needs
  their own handover and sees the delivery as not yet picked up
  (`transferHandedOver`, `currentPickupAt`).
- Desktop: the receiver types the 6 digits, then counts what arrived. The same
  managers can choose *Driver can't hand over* there and give a reason, so a
  transfer never needs a phone to be finished. Other staff are told to ask a
  manager.
- Only the receiving branch can close a transfer. The sender's side shows
  "Waiting for {branch} to confirm" until then.
- From/To always follows the goods: from `mainBranchId` to `subBranchId`, on
  both sides.

### Tap (NFC)

The tap carries the same payload as the QR and is verified by the same
`verifyHandover`, so it proves exactly what a scan does. Dart:
`flipper_dashboard/lib/features/transfer_handover/handover_nfc.dart`.

- **Driver's phone (Android only)** acts as a contactless card while *Hand
  over* is open: `HandoverHceService` (`apps/flipper/android/.../rw/flipper/`)
  answers the private AID `F0464C495050455201` (`F0` + "FLIPPER" + version
  `01`, in `res/xml/handover_apdu_service.xml`, category `other`, unlocked
  phone only). The screen hands it the current payload over the
  `rw.flipper/handover_hce` channel with a deadline of the end of the code's
  30 s step (+2 s), and clears it when the screen closes or the handover lands.
  After the deadline the service answers `69 85`, so a phone left in a pocket
  never hands out an old code. `SELECT` and `GET DATA` (`80 CA`) both return
  `<payload> 90 00`.
- **Receiver's phone** reads it with `nfc_manager`: on Android, reader mode
  runs silently beside the camera for the whole step ("Or hold Jean's phone to
  the back of this one"); a read that breaks off is not counted as a wrong
  code.
- **iPhone driver**: QR only. iOS does not let an app act as a card.
- **iPhone receiver**: needs Apple's NFC Tag Reading capability on the App ID
  and the `com.apple.developer.nfc.readersession.formats` (`TAG`) entitlement
  in `ios/Runner/*.entitlements`. Neither is set yet, since adding the
  entitlement before the provisioning profile has it breaks signing. Once both
  are set, build with `--dart-define=HANDOVER_NFC_IOS=true`, which shows a
  *Tap phones* button that opens iOS's reading sheet. `Info.plist` already
  lists the AID and `NFCReaderUsageDescription`.
- Phones without NFC, or with it switched off, show no tap UI. The driver's
  screen re-checks when the app comes back from settings.

## Older app versions

- An older app that approves a request credits the receiver at once and never
  sets `receiptRequired`, so nothing is ever received twice.
- A request an older app half-approved finishes the old one-step way
  (`usesTransferReceiptStep`).
- An older app on the **receiving** branch cannot confirm receipt. Its goods
  stay in transit until that till is updated.

## Not covered yet

- **iPhone receivers cannot read a tap yet**: this needs the Apple
  capability above.

- **Transit loss is not booked to the ledger.** It shows on the request (and,
  after the reporting change, on the Transfers report) only.
- **Flo cannot answer questions about transfers or in-transit stock.**
  `stock_requests` is Ditto-only and the data-connector doesn't read it. See
  the Flo coverage table in `data-connector/AGENTS.md`.
