# Bar Mode credit (tabs the guest pays later)

A guest who leaves without paying no longer pins their table. Bar Mode can
put a tab on credit and collect it later without the cashier leaving Bar
Mode.

## Putting a tab on credit

There are two ways in, and both ask for a customer and then a due date:

- **Put on credit**: a button on the tab footer (desktop) or the tab sheet
  (phone). It is shown only to cashiers who can settle. If **Settle needs a
  manager PIN** is on, a non-manager uses Settle → Credit after the PIN.
- **Credit**: a tender tile on the Settle screen, next to Cash, MoMo, Card and
  Room charge. It needs no receipt phone because the customer's phone is
  used.

These put the full bill on credit.

## Part now, the rest on credit

**Split payment** on the Settle screen offers **Credit** as a row beside Cash,
MoMo and Card, as the POS payment card does. For example, on a 7,000 bill:
Cash 3,000 and Credit 4,000. Starting the split from the Credit tile gives a
Credit row and a Cash row.

- Once a Credit row carries money, the screen asks for the customer and due
  date (the same picker), hides the receipt phone, and the button reads
  **Take RWF 3,000 · RWF 4,000 on credit** (phone: **Put RWF 4,000 on
  credit**).
- It cannot confirm while the split gives change: change is never handed back
  on a bill left partly owed.
- The bill is read again from the lines when confirmed. A round added while
  the screen was open goes onto the credit row, not the cash
  (`barCreditPayments`). If the cash, MoMo and card rows already cover the
  bill, nothing is put on credit and the cashier settles instead.
- The receipt is filed under the first tender that carries money (Cash
  above), as a POS split sale is. One payment row is written per tender: Cash
  3,000 and `CREDIT` 4,000.
- The loan opens with `cashReceived` 3,000 and `remainingBalance` 4,000
  (`parkBarTabAsLoan(alreadyPaid:)`, the same parameter Hotel uses for
  advances). The rest is collected later, as an installment.

## Model

A tab on credit is the same loan the POS parks with **Mark as loan**:

- `status` stays **PARKED**
- `isLoan: true`, with `dueDate`, `customerId`, `customerName` and
  `customerPhone`
- `paymentType: CREDIT`
- `originalLoanAmount` is the total. `cashReceived` is what was paid now
  (0 unless the bill was split), and `remainingBalance` is the rest
- `ticketName` is the customer's name
- `note` is `Bar · <table> · Opened by …`, which is how the Credit list labels
  a loan as coming from the Bar
- **`tableId` is cleared**, so the table frees up at once

So POS Tickets → Loans lists it too, and either till can collect it.

As with a POS credit sale, **the RRA receipt is filed and stock leaves when the
tab goes on credit**. This goes through `finalizeServiceModeSale` with a
`CREDIT` payment row, plus one row per tender paid now on a split. `taxAmount` is set before the write, because
data-connector books the receivable as soon as it sees a parked loan and splits
VAT out of revenue by `taxAmount`.

Code: `parkBarTabAsLoan` in `flipper_models/lib/sync/capella/mixins/bar_mixin.dart`
and `BarCredit` in `flipper_dashboard/lib/features/bar_mode/bar_credit.dart`.

## Collecting

The tables screen always shows a **Credit** button (**Credit · N** while loans are open). It
gets a red dot once a loan is overdue, and it is gated by the same manager-PIN
rule as Settle.

The Credit screen lists **every open loan in the branch, from the Bar and the
POS alike**, overdue first. Tapping a loan opens the collect sheet. The amount
starts at the full balance; the cashier can lower it for a part payment but
never raise it above the balance. Tenders are Cash, MoMo and Card.

`collectBarCreditPayment` uses the POS installment maths
(`deriveSaleCompletionState`). Each installment:

- adds to `cashReceived`
- lowers `remainingBalance`
- appends a payment row beside the earlier installments
- files no receipt and moves no stock

It is one Ditto transaction: the loan is read again by id (another till may
have taken a payment since the sheet opened), an amount above the stored
balance or a loan already paid is refused, and the loan update and its payment
row are written together, so the Cash Book never misses an installment the
balance counted.

A due date picked from the calendar means the end of that day, so a loan due
today is not overdue until tomorrow.

The last installment completes the sale: it becomes `COMPLETE` with
`isLoan: false`, and its `paymentType` becomes that installment's tender. The
sale and its lines are re-dated to that day, as a POS loan is, so the sale
appears in that day's reports.
