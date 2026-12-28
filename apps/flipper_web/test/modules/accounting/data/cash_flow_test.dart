import 'package:flipper_web/modules/accounting/data/accounting_balances.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/default_chart_of_accounts_seed.dart';
import 'package:flutter_test/flutter_test.dart';

JournalEntry _je(
  List<JournalLine> lines, {
  JournalStatus status = JournalStatus.posted,
}) => JournalEntry(
  id: 'JE',
  date: '',
  memo: '',
  ref: '',
  status: status,
  src: 'Manual',
  lines: lines,
);

({int operating, int investing, int financing, int netChange}) _flow(
  List<JournalEntry> entries,
) => cashFlowFromJournal(entries, defaultChartOfAccountsSeed);

void main() {
  test('a cash sale and its cost of goods bring in the cash received', () {
    final cf = _flow([
      _je(const [
        JournalLine(ac: '1010', dr: 11800),
        JournalLine(ac: '4010', cr: 10000),
        JournalLine(ac: '2100', cr: 1800),
        JournalLine(ac: '5010', dr: 6000),
        JournalLine(ac: '1200', cr: 6000),
      ]),
    ]);
    expect(cf, (
      operating: 11800,
      investing: 0,
      financing: 0,
      netChange: 11800,
    ));
  });

  test('equipment is investing, a loan and capital are financing', () {
    final cf = _flow([
      _je(const [
        JournalLine(ac: '1020', dr: 500000),
        JournalLine(ac: '2200', cr: 500000),
      ]),
      _je(const [
        JournalLine(ac: '1010', dr: 100000),
        JournalLine(ac: '3010', cr: 100000),
      ]),
      _je(const [
        JournalLine(ac: '1500', dr: 200000),
        JournalLine(ac: '1020', cr: 200000),
      ]),
      _je(const [
        JournalLine(ac: '6010', dr: 50000),
        JournalLine(ac: '1010', cr: 50000),
      ]),
    ]);
    expect(cf, (
      operating: -50000,
      investing: -200000,
      financing: 600000,
      netChange: 350000,
    ));
  });

  test('only the paid part of a purchase counts', () {
    final equipment = _flow([
      _je(const [
        JournalLine(ac: '1500', dr: 100),
        JournalLine(ac: '1020', cr: 20),
        JournalLine(ac: '2010', cr: 80),
      ]),
    ]);
    expect(equipment, (
      operating: 0,
      investing: -20,
      financing: 0,
      netChange: -20,
    ));

    // A loan that paid the supplier for most of the equipment.
    final onLoan = _flow([
      _je(const [
        JournalLine(ac: '1500', dr: 100),
        JournalLine(ac: '1020', cr: 20),
        JournalLine(ac: '2200', cr: 80),
      ]),
    ]);
    expect(onLoan, (
      operating: 0,
      investing: -20,
      financing: 0,
      netChange: -20,
    ));
  });

  test('a loan paid out less its fee brings in what was received', () {
    final cf = _flow([
      _je(const [
        JournalLine(ac: '1020', dr: 990),
        JournalLine(ac: '6000', dr: 10),
        JournalLine(ac: '2200', cr: 1000),
      ]),
    ]);
    expect(cf, (operating: 0, investing: 0, financing: 990, netChange: 990));
  });

  test('a part payment is shared out without losing a franc', () {
    final cf = _flow([
      _je(const [
        JournalLine(ac: '1500', dr: 100),
        JournalLine(ac: '2200', dr: 100),
        JournalLine(ac: '1020', cr: 33),
        JournalLine(ac: '2010', cr: 167),
      ]),
    ]);
    expect(cf, (operating: 0, investing: -17, financing: -16, netChange: -33));
  });

  test('money in and money out of one entry are both shown in full', () {
    final cf = _flow([
      _je(const [
        JournalLine(ac: '1010', dr: 50),
        JournalLine(ac: '4010', cr: 50),
        JournalLine(ac: '1500', dr: 100),
        JournalLine(ac: '1020', cr: 100),
      ]),
    ]);
    expect(cf, (operating: 50, investing: -100, financing: 0, netChange: -50));
  });

  test('entries that move no money change nothing', () {
    final cf = _flow([
      // Credit sale, depreciation, equipment bought on credit.
      _je(const [
        JournalLine(ac: '1100', dr: 9000),
        JournalLine(ac: '4010', cr: 9000),
      ]),
      _je(const [
        JournalLine(ac: '6900', dr: 700),
        JournalLine(ac: '1510', cr: 700),
      ]),
      _je(const [
        JournalLine(ac: '1500', dr: 4000),
        JournalLine(ac: '2010', cr: 4000),
      ]),
    ]);
    expect(cf, (operating: 0, investing: 0, financing: 0, netChange: 0));
  });

  test('a transfer to a wallet costs only its fee', () {
    final cf = _flow([
      _je(const [
        JournalLine(ac: '1021', cr: 1000),
        JournalLine(ac: '1031', dr: 990),
        JournalLine(ac: '6000', dr: 10),
      ]),
    ]);
    expect(cf, (operating: -10, investing: 0, financing: 0, netChange: -10));
  });

  test('entries waiting for approval are left out', () {
    final cf = _flow([
      _je(const [
        JournalLine(ac: '1010', dr: 5000),
        JournalLine(ac: '4010', cr: 5000),
      ], status: JournalStatus.pending),
    ]);
    expect(cf.netChange, 0);
  });

  test('a line on an account missing from the chart is operating', () {
    final cf = _flow([
      _je(const [
        JournalLine(ac: '1010', dr: 3000),
        JournalLine(ac: '9999', cr: 3000),
      ]),
    ]);
    expect(cf, (operating: 3000, investing: 0, financing: 0, netChange: 3000));
  });

  test('net change equals the change in the money accounts', () {
    final entries = [
      _je(const [
        JournalLine(ac: '1022', dr: 7000),
        JournalLine(ac: '1100', cr: 7000),
      ]),
      _je(const [
        JournalLine(ac: '2010', dr: 2500),
        JournalLine(ac: '1010', cr: 2500),
      ]),
    ];
    const chart = [
      ...defaultChartOfAccountsSeed,
      Account(
        code: '1022',
        name: 'Bank · Equity',
        type: AccountType.asset,
        sub: 'Current assets',
        normal: AccountNormal.debit,
        bal: 0,
      ),
    ];
    final money = accountsWithBalances(chart, entries)
        .where((a) => {'1010', '1020', '1022', '1030'}.contains(a.code))
        .fold(0, (sum, a) => sum + a.bal);
    expect(cashFlowFromJournal(entries, chart).netChange, money);
    expect(money, 4500);
  });
}
