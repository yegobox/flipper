# Print delegation

One computer takes the payment, another prints the receipt. Set per computer in
Settings → Print Delegation. There is no automatic switching.

| Setting (`DelegationMode`) | Use when | Signs with RRA | Prints |
|---|---|---|---|
| Print here (default) | It has a printer and reaches EBM | This one | This one |
| Sign and print on another computer | It can't reach the EBM server | The other one | The other one |
| Print only on another computer | It signs, but has no printer | This one (nobody without EBM) | The other one |

Covers sales, copies and refunds. Exchanges, kitchen and bar tickets, bills and
folios stay on this computer.

## Rules that must not break

- **Exactly one computer signs a receipt.** The till that took the payment owns
  the sale; the other one only adds what RRA assigned to it.
- **Never sign twice.** Every step is saved on the job before the next one
  starts. If a computer stopped while RRA was answering, the job is
  `signUnknown` and a person checks. It is never sent again by itself.
- **A sign job is only offered to another computer when RRA certainly did not
  sign it** (`DelegationJob.canGoElsewhere`). A print-only job can always go
  elsewhere, because the receiver never calls RRA.
- **Pay never waits** for the other computer.
- **A failed print is never repeated by a restart**, only by its own retries or
  when someone asks. The first one may still come out of the printer.
- **Not in local mode.** Nothing leaves that device, so `DelegationMode.of` is
  always "Print here" and the setting is hidden.
- **The receiver never opens a dialog.** It uses the saved default printer or
  the till's built-in one.

## The job

Ditto collection `transaction_delegations`.

- Sign jobs use the sale id as `_id` and the statuses older versions know
  (`delegated`, `processing`, `completed`, `failed`). Details go in extra fields
  (`step`, `stepFor`, `signedReply`, `errorMessage`, `keepsTrying`).
- `step` counts only when `stepFor` equals `delegatedAt`; otherwise it belongs to
  an earlier job of the same sale.
- Print-only jobs have their own id, `kind: 'print'` and the statuses
  `print_queued`, `print_working`, `print_done` and `print_failed`. Older
  versions ignore them, so they are not signed by mistake.
- `sentFrom` is the sending device, for the "Sent from here" list.

Computers that print for others write `printer_stations/<deviceId>` every
minute. The sender judges it by when the message arrives, not by its clock.
They never ask the OS for its printers to do so: on macOS and Linux that can
freeze the till, and on Windows a stuck lookup would hold up real receipts. They
name the saved printer, plus what the last real lookup found.

## Where things are

| Part | File |
|---|---|
| Queue and steps on the receiver | `flipper_services/lib/delegation_receiver.dart` |
| Signing and printing a job | `flipper_services/lib/delegated_receipt.dart` |
| Job, store, sending | `flipper_models/lib/delegation/` |
| Till status, lists, setup | `flipper_dashboard/lib/features/delegations/` |

## What people see

- **Sending till:** a card follows each receipt until it is printed. When it
  isn't, the card gives the reason and what to do. A note above Pay says when the
  chosen computer is offline.
- **Printing computer:** one quiet line per printed receipt. A banner and a
  system notification appear only when a receipt needs someone, once per job.
- **Print Delegation screen:** "To print here" and "Sent from here". Each receipt
  says what was sold, where it went, and Printed, PDF ready (signed, not on
  paper) or Failed. The menu
  shows a count only when something needs attention.

PostHog gets `delegated_receipt` (`outcome`, `job`, `seconds`) and
`delegation_test_print` (`outcome`, `seconds`), with nothing about the sale or
the customer.

- **Status strip:** when only the tax server is out of reach and another computer
  signs, it says where receipts are signed instead of raising an alarm. Exchanges
  are always signed on the till itself, so shops that use them are told they wait.

## One computer, one row

`DesktopDeviceRegistration` keeps each computer on one row of `devices`, found by
the `thisDeviceId` saved on it. That id survives logout and the QR login screen.
Never look a computer up by user: two computers with one id would both sign the
same receipt. If that already happened, each sees the other in
`printer_stations` (`run`), and the one with the lower `run` takes a new id, never
in the middle of a receipt.

Reinstalling after the app's data was deleted still adds a row. Remove the old
one with the bin in Settings → Print Delegation; a computer still in use comes
back when Flipper opens there.

## Not proven yet

Print only with the internet off relies on Ditto syncing directly between the
two computers. That has not been tested on real machines.

**Open PDF** (both lists, and the till's card when nothing was printed) lays out a
finished receipt from the job and opens it in the computer's own PDF app. It
never asks RRA, and the receipt still counts as not printed.

## Ticket review: Record handover

With review on, the receipt is signed at **Record handover**, in this order
(`finalizeTicketHandover`):

sign or send → mark completed → take out stock, and meanwhile print if this
computer signed → report the stock to RRA in the background.

- **Completed comes before anything slow.** Only a failed signing, or a job that
  could not be saved, leaves the ticket open.
- **`recordTicketHandover` reads the ticket back.** "Recorded" is never shown
  for a write that changed nothing.
- **The computer that signs reports the stock to RRA**, never the one that sent
  the receipt.
- **A completed ticket cannot come back.** Before Store version 1.775 (#1106) the
  signing computer saved its own copy of the whole sale, which put the ticket
  back to reviewed. `ticketHandedOverAt` on the sale's Ditto row is written
  together with the status and is not on `ITransaction`, so such a copy leaves it
  alone, and the Tickets list completes the ticket again
  (`ticket_handover_mark.dart`). Don't add it to the model.
- **Stock is tried again only while nothing was taken.** After a part of it went
  out, a second try would take that part twice, so staff are asked to check it.
- **A ticket in review, reviewed or completed never opens in the cart**
  (`ResumeTransactionService`). Mistakes are corrected with a refund or exchange.
