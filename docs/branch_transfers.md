# Branch stock transfers

Stock moves between two branches of the same business in two steps:

1. **Dispatch.** The sending branch approves a request. Its stock goes down
   at once, and RRA gets a `13` (outgoing stock movement).
2. **Receive.** The goods are now *in transit*. When they arrive, the
   requesting branch opens the request under Orders → Outgoing, taps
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
| `receipts` | receiver | `{lineId: {received, lost}}` |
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
- `custTin` is the business's own TIN. `custBhfId` is the receiver's `bhfId`
  when the receiver is on EBM; otherwise it is left out.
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

**Retries.**
- The SAR number is reserved and the leg saved as `pending` **before** it is
  posted.
- A failed leg keeps its SAR number and is re-sent by
  `retryPendingTransferLegs`. That runs, without being awaited, when Orders
  opens, and from **Retry EBM sync** on the request.
- Out legs are retried by the sender, in legs by the receiver.

## Older app versions

- An older app that approves a request credits the receiver at once and never
  sets `receiptRequired`, so nothing is ever received twice.
- A request an older app half-approved finishes the old one-step way
  (`usesTransferReceiptStep`).
- An older app on the **receiving** branch cannot confirm receipt. Its goods
  stay in transit until that till is updated.

## Not covered yet

- **Transit loss is not booked to the ledger.** It shows on the request (and,
  after the reporting change, on the Transfers report) only.
- **Flo cannot answer questions about transfers or in-transit stock.**
  `stock_requests` is Ditto-only and the data-connector doesn't read it. See
  the Flo coverage table in `data-connector/AGENTS.md`.
