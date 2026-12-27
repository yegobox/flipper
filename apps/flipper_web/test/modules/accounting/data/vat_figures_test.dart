import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/default_chart_of_accounts_seed.dart';
import 'package:flipper_web/modules/accounting/data/vat_figures.dart';
import 'package:flutter_test/flutter_test.dart';

JournalEntry _entry(
  List<(String, int, int)> lines, {
  JournalStatus status = JournalStatus.posted,
}) => JournalEntry(
  id: 'JE',
  date: 'Oct 1',
  memo: '',
  ref: '',
  status: status,
  src: 'POS',
  lines: [
    for (final (ac, dr, cr) in lines) JournalLine(ac: ac, dr: dr, cr: cr),
  ],
);

VatFigures _figures(
  List<JournalEntry> journal, [
  List<Account> chart = defaultChartOfAccountsSeed,
]) => vatFiguresFromJournal(journal, chart);

final _sale = _entry([
  ('1010', 11800, 0),
  ('4010', 0, 10000),
  ('2100', 0, 1800),
  ('5010', 6000, 0),
  ('1200', 0, 6000),
]);
final _purchase = _entry([
  ('1200', 5000, 0),
  ('2100', 900, 0),
  ('2010', 0, 5900),
]);

void main() {
  test('a sale is counted once, VAT included, and purchases are input VAT', () {
    expect(_figures([_sale, _purchase]), (
      outputVat: 1800,
      inputVat: 900,
      salesVatInclusive: 11800,
    ));
  });

  test('a refund takes its sale back', () {
    final refund = _entry([
      ('1010', 0, 11800),
      ('4010', 10000, 0),
      ('2100', 1800, 0),
      ('5010', 0, 6000),
      ('1200', 6000, 0),
    ]);
    expect(_figures([_sale, refund]), (
      outputVat: 0,
      inputVat: 0,
      salesVatInclusive: 0,
    ));
  });

  test('a purchase taken back gives back its input VAT', () {
    final voided = _entry([
      ('1200', 0, 5000),
      ('2100', 0, 900),
      ('2010', 5900, 0),
    ]);
    expect(_figures([_purchase, voided]).inputVat, 0);
  });

  test('an expense with VAT is input VAT; a sale without VAT is a sale', () {
    expect(
      _figures([
        _entry([('6030', 1000, 0), ('2100', 180, 0), ('1020', 0, 1180)]),
        _entry([('1030', 500, 0), ('4010', 0, 500)]),
      ]),
      (outputVat: 0, inputVat: 180, salesVatInclusive: 500),
    );
  });

  test('other income is a sale only with VAT; a discount lowers sales', () {
    final interest = _entry([('1020', 700, 0), ('4020', 0, 700)]);
    final service = _entry([
      ('1010', 1180, 0),
      ('4020', 0, 1000),
      ('2100', 0, 180),
    ]);
    final discounted = _entry([
      ('1010', 400, 0),
      ('4090', 100, 0),
      ('4010', 0, 500),
    ]);
    int sales(JournalEntry e) => _figures([e]).salesVatInclusive;
    expect(
      [sales(interest), sales(service), sales(discounted)],
      [0, 1180, 400],
    );
  });

  test('paying RRA is neither input nor output VAT', () {
    // As is a corrected entry that kept an empty stock line.
    for (final bank in ['1010', '1020', '1021', '1031']) {
      expect(
        _figures([
          _entry([('2100', 900, 0), (bank, 0, 900), ('1200', 0, 0)]),
        ]),
        (outputVat: 0, inputVat: 0, salesVatInclusive: 0),
      );
    }
  });

  test('entries not posted yet do not count', () {
    final lines = [('1010', 118, 0), ('4010', 0, 100), ('2100', 0, 18)];
    expect(
      _figures([
        _entry(lines, status: JournalStatus.pending),
        _entry(lines, status: JournalStatus.draft),
      ]),
      (outputVat: 0, inputVat: 0, salesVatInclusive: 0),
    );
  });
}
