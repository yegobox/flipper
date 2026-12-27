import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flipper_accounting/closed_periods.dart';
import 'package:flipper_accounting/liquid_accounts.dart'
    show providerAccountFor, providerChartAccount;
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/default_chart_of_accounts_seed.dart';
import 'package:flipper_web/modules/accounting/data/services/bank_balance_service.dart';
import 'package:flipper_web/modules/accounting/data/services/bank_statement_service.dart';
import 'package:flipper_web/modules/accounting/views/desktop/other_desktop_views.dart';
import 'package:flipper_web/modules/accounting/widgets/status_pill.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

import '../../../helpers/accounting_unit_test_overrides.dart';
import '../../../helpers/books_message.dart';
import '../../../helpers/fake_accounting_ledger_repository.dart';

/// Hands the import a one-page "PDF" without a native file dialog.
class _FakePicker extends FilePicker {
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => FilePickerResult([
    PlatformFile(
      name: 'momo.pdf',
      size: 3,
      bytes: Uint8List.fromList([1, 2, 3]),
    ),
  ]);
}

/// A ledger whose writes fail.
class _FailingLedger extends _Ledger {
  _FailingLedger(super.linesByAccount, {this.error});

  final Object? error;

  @override
  Future<String> createJournalEntry({
    required String businessId,
    required JournalEntry entry,
    String? transactionId,
    String? journalCode,
    String? entryId,
  }) async => throw error ?? StateError('ledger down');
}

class _FakeStatements extends BankStatementService {
  _FakeStatements(this.statement);

  final ParsedStatement statement;

  @override
  Future<ParsedStatement> parse(Uint8List pdfBytes) async => statement;
}

/// A statement service that takes until [read] completes.
class _SlowStatements extends BankStatementService {
  final read = Completer<ParsedStatement>();

  @override
  Future<ParsedStatement> parse(Uint8List pdfBytes) => read.future;
}

/// A statement service that cannot read the file.
class _UnreadableStatements extends BankStatementService {
  @override
  Future<ParsedStatement> parse(Uint8List pdfBytes) async =>
      throw StateError('unreadable');
}

/// Bank SMS balances as the data-connector serves them to an owner, or (with
/// `balances: null`) to a user who may not see them.
class _FakeBalances extends BankBalanceService {
  _FakeBalances(
    this._balances, {
    this.alertLevels = const {},
    this.failSave = false,
  });

  final SmsBalances? _balances;
  final Map<String, SmsBalanceAlert> alertLevels;
  final bool failSave;
  final saved = <(String, int)>[];

  @override
  Future<SmsBalances?> balances() async => _balances;

  @override
  Future<Map<String, SmsBalanceAlert>> alerts() async => alertLevels;

  @override
  Future<void> setAlert({
    required String bankAccountCode,
    required int threshold,
    bool enabled = true,
  }) async {
    if (failSave) throw BankBalanceException('down');
    saved.add((bankAccountCode, threshold));
  }
}

typedef _Upsert = ({
  String business,
  String? id,
  String account,
  BankLine line,
  String? matchedEntry,
});

/// Bank lines per ledger account, delivered a beat late like a real stream.
class _Ledger extends FakeAccountingLedgerRepository {
  _Ledger(this.linesByAccount, {super.entries});

  final Map<String, List<BankLine>> linesByAccount;
  final upserts = <_Upsert>[];

  /// The business of each entry written.
  final entryBusinesses = <String>[];

  /// Set to hold the journal, or the writing of an entry, until it completes.
  Completer<void>? journalGate;
  Completer<void>? writeGate;

  @override
  Stream<List<JournalEntry>> watchJournalEntries({
    required String businessId,
    DateTime? startDate,
    DateTime? endDate,
  }) async* {
    await journalGate?.future;
    yield entries;
  }

  @override
  Future<String> createJournalEntry({
    required String businessId,
    required JournalEntry entry,
    String? transactionId,
    String? journalCode,
    String? entryId,
  }) async {
    await writeGate?.future;
    entryBusinesses.add(businessId);
    return super.createJournalEntry(
      businessId: businessId,
      entry: entry,
      transactionId: transactionId,
      journalCode: journalCode,
      entryId: entryId,
    );
  }

  @override
  Stream<List<BankLine>> watchBankLines({
    required String businessId,
    String bankAccountCode = '1020',
  }) => Stream.fromFuture(
    Future.delayed(
      const Duration(milliseconds: 10),
      () => linesByAccount[bankAccountCode] ?? const <BankLine>[],
    ),
  );

  @override
  Future<void> upsertBankLine({
    required String businessId,
    required BankLine line,
    String bankAccountCode = '1020',
    String? id,
    String? matchedJournalEntryId,
    String? matchedEntryNumber,
  }) async => upserts.add((
    business: businessId,
    id: id,
    account: bankAccountCode,
    line: line,
    matchedEntry: matchedJournalEntryId,
  ));
}

/// A ledger that gives back the bank lines written to it.
class _StoringLedger extends _Ledger {
  _StoringLedger() : super({});

  final _stored = <String, BankLine>{};

  @override
  Map<String, List<BankLine>> get linesByAccount => {
    '1020': _stored.values.toList(),
  };

  @override
  Future<void> upsertBankLine({
    required String businessId,
    required BankLine line,
    String bankAccountCode = '1020',
    String? id,
    String? matchedJournalEntryId,
    String? matchedEntryNumber,
  }) async {
    _stored[id!] = line;
    return super.upsertBankLine(
      businessId: businessId,
      line: line,
      bankAccountCode: bankAccountCode,
      id: id,
      matchedJournalEntryId: matchedJournalEntryId,
      matchedEntryNumber: matchedEntryNumber,
    );
  }
}

/// A ledger that sends the page its bank lines, then nothing more.
class _SilentLedger extends _Ledger {
  _SilentLedger(super.linesByAccount, {super.entries});

  var _asked = false;

  @override
  Stream<List<BankLine>> watchBankLines({
    required String businessId,
    String bankAccountCode = '1020',
  }) {
    if (_asked) return StreamController<List<BankLine>>().stream;
    _asked = true;
    return super.watchBankLines(
      businessId: businessId,
      bankAccountCode: bankAccountCode,
    );
  }
}

const _bankSms = BankLine(
  date: 'Oct 14',
  desc: 'BK · to Jane',
  amt: -2000,
  matched: false,
  id: 'bank-sms',
  source: 'sms',
  isoDate: '2026-10-14',
);

const _momoSms = BankLine(
  date: 'Oct 14',
  desc: 'MoMo · from Eric',
  amt: 5000,
  matched: false,
  id: 'momo-sms',
  source: 'sms',
  isoDate: '2026-10-14',
);

/// The business that is open.
final _openBusiness = StateProvider((ref) => 'biz');

Future<void> _pump(
  WidgetTester tester,
  _Ledger ledger, {
  ParsedStatement statement = const ParsedStatement(),
  BankStatementService? statements,
  BankBalanceService? balances,
  List<Account> chart = defaultChartOfAccountsSeed,
}) async {
  tester.view.physicalSize = const Size(1400, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...accountingUnitTestOverrides(),
        accountingLedgerRepositoryProvider.overrideWithValue(ledger),
        accountingBusinessIdProvider.overrideWith(
          (ref) => ref.watch(_openBusiness),
        ),
        accountingAccountsProvider.overrideWithValue(chart),
        accountingCurrencyProvider.overrideWithValue('RWF'),
        accountingPeriodLabelProvider.overrideWithValue('Oct 2026'),
        bankStatementServiceProvider.overrideWithValue(
          statements ?? _FakeStatements(statement),
        ),
        if (balances != null)
          bankBalanceServiceProvider.overrideWithValue(balances),
      ],
      child: MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: const Scaffold(body: AccountingBankRecView()),
      ),
    ),
  );
  await _settle(tester);
}

/// Lets the ledger's late stream deliver, then settles the frames.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 20));
  await tester.pumpAndSettle();
}

Future<void> _pickMomo(WidgetTester tester) =>
    tester.tap(find.text('Mobile money (1030)'));

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));

List<(String, int, int)> _posted(JournalEntry entry) => [
  for (final l in entry.lines) (l.ac, l.dr, l.cr),
];

void main() {
  setUp(() => FilePicker.platform = _FakePicker());

  testWidgets('a statement imported on MoMo reuses that account\'s SMS line', (
    tester,
  ) async {
    final ledger = _Ledger({
      '1020': [_bankSms],
      '1030': [_momoSms],
    });
    await _pump(
      tester,
      ledger,
      statement: const ParsedStatement(
        bankName: 'MTN MoMo',
        lines: [
          ParsedStatementLine(
            date: '2026-10-14',
            description: 'MOMO RECEIVED ERIC',
            credit: 5000,
          ),
          ParsedStatementLine(
            date: '2026-10-14',
            description: 'TRANSFER JANE',
            debit: 2000,
          ),
        ],
      ),
    );
    expect(find.text('BK · to Jane'), findsOneWidget);

    // Import straight after switching, before MoMo's lines have arrived: the
    // Bank account's SMS lines must not stand in for the MoMo statement.
    await _pickMomo(tester);
    await tester.tap(find.text('Import statement'));
    await _settle(tester);

    expect(find.text('MoMo · from Eric'), findsOneWidget);
    expect(find.text('TRANSFER JANE'), findsOneWidget);
    expect(find.text('MOMO RECEIVED ERIC'), findsNothing);
    expect(find.text('BK · to Jane'), findsNothing);
    // Only the statement line with no SMS twin is written, on MoMo.
    expect(ledger.upserts, hasLength(1));
    expect(ledger.upserts.single.account, '1030');
    expect(ledger.upserts.single.line.desc, 'TRANSFER JANE');
    expect(ledger.upserts.single.line.isoDate, '2026-10-14');
    expect(find.text('Statement imported'), findsOneWidget);
  });

  testWidgets('equal charges in one statement stay separate', (tester) async {
    const fee = ParsedStatementLine(
      date: '2026-10-14',
      description: 'Withdrawal fee',
      debit: 300,
    );
    final ledger = _StoringLedger();
    await _pump(
      tester,
      ledger,
      statement: const ParsedStatement(
        bankName: 'BK',
        lines: [
          fee,
          fee,
          ParsedStatementLine(
            date: '2026-10-14',
            description: 'TRANSFER JANE',
            debit: 2000,
          ),
        ],
      ),
    );
    await tester.tap(find.text('Import statement'));
    await _settle(tester);
    expect(find.text('Withdrawal fee'), findsNWidgets(2));
    final ids = [for (final u in ledger.upserts) u.id];
    expect(ids.toSet(), hasLength(3));
    // The first keeps the id every imported line had before.
    expect(
      ids.first,
      const Uuid().v5(
        Namespace.url.value,
        'flipper:bank-line:biz:Oct 14:-300:Withdrawal fee',
      ),
    );

    // Each is paid by its own entry: the second does not take the first's.
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('Match').first);
      await _settle(tester);
      await tester.tap(find.text('Bank fee / charge'));
      await _settle(tester);
    }
    expect(ledger.entries.map(_posted), [
      [('6000', 300, 0), ('1020', 0, 300)],
      [('6000', 300, 0), ('1020', 0, 300)],
    ]);
    expect(ledger.entries.map((e) => e.uuid).toSet(), hasLength(2));

    // The same statement again updates the same three lines.
    ledger.upserts.clear();
    await tester.tap(find.text('Import statement'));
    await _settle(tester);
    expect([for (final u in ledger.upserts) u.id], ids);
  });

  testWidgets('a match goes on when the stored lines do not come', (
    tester,
  ) async {
    const entry = JournalEntry(
      id: 'JE-9',
      date: 'Oct 14',
      memo: 'Fee',
      ref: 'JE-9',
      status: JournalStatus.posted,
      src: 'Manual',
      lines: [
        JournalLine(ac: '6000', dr: 300),
        JournalLine(ac: '1020', cr: 300),
      ],
      uuid: 'je-uuid-9',
    );
    BankLine fee(String id, {bool matched = false}) => BankLine(
      date: 'Oct 14',
      desc: 'Fee',
      amt: -300,
      matched: matched,
      je: matched ? 'JE-9' : null,
      id: id,
    );
    final ledger = _SilentLedger(
      {
        '1020': [fee('a', matched: true), fee('b')],
      },
      entries: [entry],
    );
    await _pump(tester, ledger);
    await tester.tap(find.text('Match'));
    await tester.pump(const Duration(seconds: 5));
    await _settle(tester);

    // The lines on screen say the entry is taken, so a new one is offered.
    expect(ledger.upserts, isEmpty);
    expect(find.text('Bank fee / charge'), findsOneWidget);
  });

  testWidgets('without a business, a match reads no stored lines', (
    tester,
  ) async {
    final ledger = _Ledger({
      '1020': const [
        BankLine(date: 'Oct 14', desc: 'Fee', amt: -300, matched: false),
      ],
    });
    await _pump(tester, ledger);
    final lines = _container(tester).read(accountingBankLinesProvider);
    _container(tester).read(_openBusiness.notifier).state = '';
    await tester.pump();
    _container(tester).read(bankRecLocalLinesProvider.notifier).state = lines;
    await _settle(tester);
    await tester.tap(find.text('Match'));
    await _settle(tester);
    expect(find.text('Bank fee / charge'), findsOneWidget);
  });

  testWidgets('matching an SMS line keeps its stored id and account', (
    tester,
  ) async {
    final ledger = _Ledger(
      {
        '1030': [_momoSms],
      },
      entries: const [
        JournalEntry(
          id: 'JE-7',
          date: 'Oct 14',
          memo: 'MoMo sale',
          ref: 'JE-7',
          status: JournalStatus.posted,
          src: 'POS',
          lines: [
            JournalLine(ac: '1030', dr: 5000),
            JournalLine(ac: '4010', cr: 5000),
          ],
          uuid: 'je-uuid-7',
        ),
      ],
    );
    await _pump(tester, ledger);
    await _pickMomo(tester);
    await _settle(tester);

    await tester.tap(find.text('Match'));
    await _settle(tester);

    expect(find.text('Bank line matched'), findsOneWidget);
    expect(find.text('JE-7'), findsOneWidget);
    final upsert = ledger.upserts.single;
    expect(upsert.id, 'momo-sms');
    expect(upsert.account, '1030');
    expect(upsert.matchedEntry, 'je-uuid-7');
    expect(upsert.line.matched, isTrue);
    expect(upsert.line.source, 'sms');
  });

  testWidgets('a statement that cannot be read says the import failed', (
    tester,
  ) async {
    await _pump(
      tester,
      _Ledger({'1020': const []}),
      statements: _UnreadableStatements(),
    );
    await tester.tap(find.text('Import statement'));
    await _settle(tester);
    expectMessage(
      tester,
      booksEn.booksImportFailed,
      detail: 'unreadable',
      tone: FlipperMessageTone.error,
    );
  });

  testWidgets('clearing an import and finishing a reconciliation', (
    tester,
  ) async {
    await _pump(
      tester,
      _Ledger({
        '1020': const [
          BankLine(date: 'Oct 14', desc: 'Fee', amt: -300, matched: true),
        ],
      }),
    );
    await tester.tap(find.text(booksEn.booksFinishReconciliation));
    await _settle(tester);
    expectMessage(tester, booksEn.booksReconciliationComplete);
    expect(find.text(booksEn.booksReconciled), findsOneWidget);

    await tester.tap(find.text('Clear import'));
    await _settle(tester);
    await tester.tap(find.text('Clear'));
    await _settle(tester);
    expectMessage(
      tester,
      'Bank import cleared',
      detail: 'You can import a statement again',
    );
  });

  testWidgets('a bank line whose entry cannot be written says so', (
    tester,
  ) async {
    const charge = BankLine(
      date: 'Oct 14',
      desc: 'Withdrawal fee',
      amt: -300,
      matched: false,
      isoDate: '2026-10-14',
    );
    await _pump(
      tester,
      _FailingLedger({
        '1020': [charge],
      }),
    );
    await tester.tap(find.text('Match'));
    await _settle(tester);
    await tester.tap(find.byType(ListTile).first);
    await _settle(tester);
    expectMessage(
      tester,
      booksEn.booksCouldNotCreateEntry,
      detail: 'ledger down',
      tone: FlipperMessageTone.error,
    );
  });

  testWidgets('a bank line of a closed month says which month to reopen', (
    tester,
  ) async {
    const charge = BankLine(
      date: 'Oct 14',
      desc: 'Withdrawal fee',
      amt: -300,
      matched: false,
      isoDate: '2026-10-14',
    );
    await _pump(
      tester,
      _FailingLedger({
        '1020': [charge],
      }, error: ClosedPeriodException(DateTime(2026, 10, 14))),
    );
    await tester.tap(find.text('Match'));
    await _settle(tester);
    await tester.tap(find.byType(ListTile).first);
    await _settle(tester);
    expectMessage(
      tester,
      booksEn.booksCouldNotCreateEntry,
      detail: booksEn.booksMonthIsClosed('Oct 2026'),
      tone: FlipperMessageTone.error,
    );
  });

  testWidgets('a categorised MoMo charge posts against Mobile money', (
    tester,
  ) async {
    const charge = BankLine(
      date: 'Oct 14',
      desc: 'Withdrawal fee',
      amt: -300,
      matched: false,
    );
    final ledger = _Ledger({
      '1030': [charge],
    });
    await _pump(tester, ledger);
    await _pickMomo(tester);
    await _settle(tester);

    await tester.tap(find.text('Match'));
    await _settle(tester);
    await tester.tap(find.text('Bank fee / charge'));
    await _settle(tester);

    final entry = ledger.entries.single;
    expect(_posted(entry), [('6000', 300, 0), ('1030', 0, 300)]);
    final upsert = ledger.upserts.single;
    expect(upsert.account, '1030');
    // A line without a stored id is keyed the way the import keys it.
    expect(upsert.id, isNotNull);
    expect(upsert.matchedEntry, entry.uuid);
    expectMessage(
      tester,
      booksEn.booksEntryCreatedMatched,
      detail: 'Bank fee / charge — 300 on Mobile money (${entry.ref})',
    );
  });

  for (final (tab, account, amount, offered, posted) in [
    (
      'Mobile money (1030)',
      '1030',
      -5000,
      ['Transfer to cash', 'Transfer to bank'],
      [('1020', 5000, 0), ('1030', 0, 5000)],
    ),
    (
      'Mobile money (1030)',
      '1030',
      5000,
      ['Transfer from cash', 'Transfer from bank'],
      [('1030', 5000, 0), ('1020', 0, 5000)],
    ),
    (
      'Bank (1020)',
      '1020',
      -5000,
      ['Transfer to cash', 'Transfer to Mobile Money'],
      [('1030', 5000, 0), ('1020', 0, 5000)],
    ),
    (
      'MTN MoMo',
      '1031',
      5000,
      [
        'Transfer from cash',
        'Transfer from bank',
        'Transfer from Mobile Money',
      ],
      [('1031', 5000, 0), ('1030', 0, 5000)],
    ),
  ]) {
    testWidgets('$amount on $account is a transfer with another account', (
      tester,
    ) async {
      final ledger = _Ledger({
        account: [
          BankLine(
            date: 'Oct 14',
            desc: 'Moved money',
            amt: amount,
            matched: false,
          ),
        ],
      });
      await _pump(
        tester,
        ledger,
        chart: [
          ...defaultChartOfAccountsSeed,
          providerChartAccount(providerAccountFor('1031')!),
        ],
      );
      await tester.tap(find.text(tab));
      await _settle(tester);
      await tester.tap(find.text('Match'));
      await _settle(tester);

      expect([
        for (final text in tester.widgetList<Text>(
          find.textContaining(RegExp('^Transfer ')),
        ))
          text.data,
      ], offered);
      await tester.tap(find.text(offered.last));
      await _settle(tester);
      expect(_posted(ledger.entries.single), posted);
      expect(ledger.upserts.single.account, account);
    });
  }

  group('the user moves on while the page is busy', () {
    const fee = BankLine(
      date: 'Oct 14',
      desc: 'Account fee',
      amt: -300,
      matched: false,
      id: '0f1e2d3c-fee0-4000-8000-000000000001',
    );
    const feePaid = JournalEntry(
      id: 'JE-9',
      date: 'Oct 14',
      memo: 'Account fee',
      ref: 'JE-9',
      status: JournalStatus.posted,
      src: 'Manual',
      lines: [
        JournalLine(ac: '6000', dr: 300),
        JournalLine(ac: '1020', cr: 300),
      ],
      uuid: 'je-uuid-9',
    );
    _Ledger bankAndMomo({List<JournalEntry>? entries}) => _Ledger({
      '1020': [fee],
      '1030': [_momoSms],
    }, entries: entries);

    /// Mobile money is on screen, and its own line is still open.
    void expectMomoAsItWas() {
      expect(find.text('MoMo · from Eric'), findsOneWidget);
      expect(find.text('Match'), findsOneWidget);
      expect(find.byType(MatchedPill), findsNothing);
    }

    testWidgets('a match found late stays on the account it was asked for', (
      tester,
    ) async {
      final ledger = bankAndMomo(entries: [feePaid])..journalGate = Completer();
      await _pump(tester, ledger);
      await tester.tap(find.text('Match'));
      await tester.pump();
      await _pickMomo(tester);
      await _settle(tester);

      ledger.journalGate!.complete();
      await _settle(tester);
      final upsert = ledger.upserts.single;
      expect(
        (upsert.id, upsert.account, upsert.matchedEntry),
        (fee.id, '1020', 'je-uuid-9'),
      );
      expectMomoAsItWas();
    });

    testWidgets('an entry made late is posted on the account it is for', (
      tester,
    ) async {
      final ledger = bankAndMomo()..journalGate = Completer();
      await _pump(tester, ledger);
      await tester.tap(find.text('Match'));
      await tester.pump();
      await _pickMomo(tester);
      await _settle(tester);

      ledger.journalGate!.complete();
      await _settle(tester);
      await tester.tap(find.text('Bank fee / charge'));
      await _settle(tester);
      expect(_posted(ledger.entries.single), [
        ('6000', 300, 0),
        ('1020', 0, 300),
      ]);
      expect(ledger.upserts.single.account, '1020');
      expectMomoAsItWas();
    });

    testWidgets('a line whose entry is still being written keeps its account', (
      tester,
    ) async {
      final ledger = bankAndMomo()..writeGate = Completer();
      await _pump(tester, ledger);
      await tester.tap(find.text('Match'));
      await _settle(tester);
      await tester.tap(find.text('Bank fee / charge'));
      await _settle(tester);
      await _pickMomo(tester);
      await _settle(tester);

      ledger.writeGate!.complete();
      await _settle(tester);
      expect(ledger.upserts.single.account, '1020');
      expectMomoAsItWas();
    });

    testWidgets('a line is matched in its own shop when another is opened', (
      tester,
    ) async {
      final ledger = bankAndMomo()..journalGate = Completer();
      await _pump(tester, ledger);
      await tester.tap(find.text('Match'));
      await tester.pump();
      _container(tester).read(_openBusiness.notifier).state = 'biz-2';
      await _settle(tester);

      ledger.journalGate!.complete();
      await _settle(tester);
      await tester.tap(find.text('Bank fee / charge'));
      await _settle(tester);
      expect(ledger.entryBusinesses, ['biz']);
      expect(ledger.upserts.single.business, 'biz');
    });

    testWidgets('a line the ledger sends again is still marked matched', (
      tester,
    ) async {
      final ledger = bankAndMomo(entries: [feePaid])..journalGate = Completer();
      await _pump(tester, ledger);
      await tester.tap(find.text('Match'));
      await tester.pump();
      ledger.linesByAccount['1020'] = [_bankSms, fee.copyWith()];
      _container(tester).invalidate(bankLinesStreamProvider);
      await _settle(tester);

      ledger.journalGate!.complete();
      await _settle(tester);
      expect(find.byType(MatchedPill), findsOneWidget);
      expect(find.text('JE-9'), findsOneWidget);
      expect(find.text('BK · to Jane'), findsOneWidget);
      expect(find.text('Match'), findsOneWidget);
    });

    testWidgets('a line imported again is still marked matched', (
      tester,
    ) async {
      final ledger = bankAndMomo(entries: [feePaid]);
      await _pump(
        tester,
        ledger,
        statement: const ParsedStatement(
          bankName: 'BK',
          lines: [
            ParsedStatementLine(
              date: '2026-10-14',
              description: 'Account fee',
              debit: 300,
            ),
          ],
        ),
      );
      await tester.tap(find.text('Import statement'));
      await _settle(tester);
      ledger.journalGate = Completer();
      await tester.tap(find.text('Match'));
      await tester.pump();
      await tester.tap(find.text('Import statement'));
      await _settle(tester);
      expect(find.byType(MatchedPill), findsNothing);

      ledger.journalGate!.complete();
      await _settle(tester);
      expect(find.byType(MatchedPill), findsOneWidget);
      expect(find.text('Match'), findsNothing);
      expect(ledger.upserts.map((u) => u.id).toSet(), hasLength(1));
    });

    testWidgets('the second of two equal lines is matched where it is tapped', (
      tester,
    ) async {
      const fee = ParsedStatementLine(
        date: '2026-10-14',
        description: 'Account fee',
        debit: 300,
      );
      await _pump(
        tester,
        bankAndMomo(entries: [feePaid]),
        statement: const ParsedStatement(bankName: 'BK', lines: [fee, fee]),
      );
      await tester.tap(find.text('Import statement'));
      await _settle(tester);
      await tester.tap(find.text('Match').last);
      await _settle(tester);
      expect(
        tester.getTopLeft(find.byType(MatchedPill)).dy,
        greaterThan(tester.getTopLeft(find.text('Match')).dy),
      );
    });

    testWidgets('a statement read late is saved where Import was tapped', (
      tester,
    ) async {
      final ledger = bankAndMomo();
      final statements = _SlowStatements();
      await _pump(tester, ledger, statements: statements);
      await tester.tap(find.text('Import statement'));
      await _settle(tester);
      await _pickMomo(tester);
      await _settle(tester);

      statements.read.complete(
        const ParsedStatement(
          bankName: 'BK',
          closingBalance: 90000,
          lines: [
            ParsedStatementLine(
              date: '2026-10-14',
              description: 'TRANSFER JANE',
              debit: 2000,
            ),
          ],
        ),
      );
      await _settle(tester);
      expectMessage(tester, 'Statement imported');
      final upsert = ledger.upserts.single;
      expect((upsert.business, upsert.account), ('biz', '1020'));
      expectMomoAsItWas();
      expect(find.text('TRANSFER JANE'), findsNothing);
      expect(find.text('from imported statement'), findsNothing);
    });
  });

  testWidgets('the header names the picked account', (tester) async {
    final ledger = _Ledger({'1030': const []});
    await _pump(tester, ledger);
    expect(find.text('Bank · statement Oct 2026 · RWF'), findsOneWidget);
    await _pickMomo(tester);
    await _settle(tester);
    expect(
      find.text('Mobile Money (MoMo) · statement Oct 2026 · RWF'),
      findsOneWidget,
    );

    // A chart without the account.
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, ledger, chart: const []);
    await _pickMomo(tester);
    await _settle(tester);
    expect(
      find.text('Mobile money · statement Oct 2026 · RWF'),
      findsOneWidget,
    );
  });

  testWidgets('a match on another account names both accounts', (tester) async {
    final ledger = _Ledger(
      {
        '1030': [_momoSms],
      },
      entries: const [
        JournalEntry(
          id: 'JE-8',
          date: 'Oct 14',
          memo: 'Bank sale',
          ref: 'JE-8',
          status: JournalStatus.posted,
          src: 'POS',
          lines: [
            JournalLine(ac: '1020', dr: 5000),
            JournalLine(ac: '4010', cr: 5000),
          ],
          uuid: 'je-uuid-8',
        ),
      ],
    );
    await _pump(tester, ledger);
    await _pickMomo(tester);
    await _settle(tester);
    await tester.tap(find.text('Match'));
    await _settle(tester);

    expect(
      find.text(
        'This journal entry moves 5,000 on Bank (1020), '
        'not Mobile money (1030). Match anyway?',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await _settle(tester);
    expect(ledger.upserts, isEmpty);
  });

  group('bank SMS balance check', () {
    final asOf = DateTime(2026, 10, 22, 18, 11);
    SmsBalances owner({bool stale = false, bool twoAccounts = false}) =>
        SmsBalances(
          accounts: [
            SmsAccountBalance(
              bankAccountCode: '1020',
              providerLabel: 'BK',
              ownAccount: '****0042',
              balance: twoAccounts ? 6000 : 10000,
              observedAt: asOf,
              stale: stale,
            ),
            if (twoAccounts)
              SmsAccountBalance(
                bankAccountCode: '1020',
                providerLabel: 'Equity',
                balance: 4000,
                observedAt: asOf,
              ),
          ],
          totals: [
            SmsBalanceTotal(
              bankAccountCode: '1020',
              balance: 10000,
              observedAt: asOf,
              stale: stale,
            ),
          ],
        );

    testWidgets('the bank\'s balance is set against Books and the gap closed', (
      tester,
    ) async {
      final ledger = _Ledger({
        '1020': [_bankSms],
      });
      await _pump(tester, ledger, balances: _FakeBalances(owner()));

      expect(find.text('Bank SMS balance check'), findsOneWidget);
      expect(find.text('from bank SMS · 22 Oct, 18:11'), findsOneWidget);
      // Books holds nothing yet; the unmatched SMS line (−2,000) explains
      // part of the 10,000 gap, the rest is unexplained.
      expect(find.text('1 SMS line not matched yet'), findsOneWidget);
      expect(find.text('(2,000)'), findsWidgets);
      expect(
        find.descendant(
          of: find.byKey(const Key('sms-balance-unexplained')),
          matching: find.text('12,000'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('sms-balance-stale')), findsNothing);

      await tester.tap(find.byKey(const Key('sms-balance-adjust')));
      await _settle(tester);
      await tester.tap(find.text('Owner added money'));
      await _settle(tester);

      final entry = ledger.entries.single;
      expect(_posted(entry), [('1020', 12000, 0), ('3010', 0, 12000)]);
      expect(entry.uuid, startsWith('je_bankrec_bal_1020_'));
      expect(entry.memo, 'Owner added money · Balance per bank SMS');
      expectMessage(
        tester,
        'Entry created & matched',
        detail: 'Owner added money — 12,000 on Bank (${entry.ref})',
      );
    });

    testWidgets('a statement without a closing balance credits the SMS', (
      tester,
    ) async {
      await _pump(
        tester,
        _Ledger({'1020': const []}),
        balances: _FakeBalances(owner()),
        statement: const ParsedStatement(
          bankName: 'BK',
          lines: [
            ParsedStatementLine(
              date: '2026-10-14',
              description: 'TRANSFER JANE',
              debit: 2000,
            ),
          ],
        ),
      );
      await tester.tap(find.text('Import statement'));
      await _settle(tester);

      // The KPI shows the SMS balance, so its footnote must say so too.
      expect(find.text('from bank SMS · 22 Oct, 18:11'), findsOneWidget);
      expect(find.text('from imported statement'), findsNothing);
    });

    testWidgets('a statement with a closing balance names the statement', (
      tester,
    ) async {
      await _pump(
        tester,
        _Ledger({'1020': const []}),
        balances: _FakeBalances(owner()),
        statement: const ParsedStatement(
          bankName: 'BK',
          closingBalance: 15000,
          lines: [
            ParsedStatementLine(
              date: '2026-10-14',
              description: 'TRANSFER JANE',
              debit: 2000,
            ),
          ],
        ),
      );
      await tester.tap(find.text('Import statement'));
      await _settle(tester);
      expect(find.text('from imported statement'), findsOneWidget);
      expect(find.text('from bank SMS · 22 Oct, 18:11'), findsNothing);
    });

    testWidgets('a cancelled or failed adjustment posts nothing', (
      tester,
    ) async {
      final ledger = _FailingLedger({'1020': const []});
      await _pump(tester, ledger, balances: _FakeBalances(owner()));
      await tester.tap(find.byKey(const Key('sms-balance-adjust')));
      await _settle(tester);
      await tester.tap(find.text('Cancel'));
      await _settle(tester);
      expect(ledger.entries, isEmpty);

      await tester.tap(find.byKey(const Key('sms-balance-adjust')));
      await _settle(tester);
      await tester.tap(find.text('Owner added money'));
      await _settle(tester);
      expect(find.text('Could not create entry'), findsOneWidget);
    });

    testWidgets('alert levels are saved, and failures are said', (
      tester,
    ) async {
      final service = _FakeBalances(
        owner(stale: true, twoAccounts: true),
        alertLevels: const {
          '1020': SmsBalanceAlert(bankAccountCode: '1020', threshold: 3000),
        },
      );
      await _pump(tester, _Ledger({'1020': const []}), balances: service);

      // Every account under the code, and a warning when it has gone quiet.
      expect(find.text('BK ****0042'), findsOneWidget);
      expect(find.text('6,000'), findsOneWidget);
      expect(find.text('Equity'), findsOneWidget);
      expect(find.text('4,000'), findsOneWidget);
      expect(find.byKey(const Key('sms-balance-stale')), findsOneWidget);
      expect(find.text('3000'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('sms-balance-alert-field')),
        '5000',
      );
      await tester.tap(find.byKey(const Key('sms-balance-alert-save')));
      await _settle(tester);
      expect(service.saved, [('1020', 5000)]);
      expect(find.text('Alert level saved'), findsOneWidget);

      final failing = _FakeBalances(owner(), failSave: true);
      await _pump(tester, _Ledger({'1020': const []}), balances: failing);
      await tester.enterText(
        find.byKey(const Key('sms-balance-alert-field')),
        '5000',
      );
      await tester.tap(find.byKey(const Key('sms-balance-alert-save')));
      await _settle(tester);
      expect(find.text('Could not save the alert level'), findsOneWidget);
    });

    testWidgets('a bank with its own account gets its own tab and balance', (
      tester,
    ) async {
      // BK's first SMS added "Bank · BK" (1021); Equity has no account yet.
      final chart = [
        ...defaultChartOfAccountsSeed,
        providerChartAccount(providerAccountFor('1021')!),
      ];
      final ledger = _Ledger({
        '1020': const [],
        '1021': const [_bankSms],
      });
      await _pump(
        tester,
        ledger,
        balances: _FakeBalances(owner(twoAccounts: true)),
        chart: chart,
      );
      // The tab, and the chip of BK's own account row.
      expect(find.text('BK'), findsNWidgets(2));
      // Equity has no tab of its own: it is only a row of the Bank balance.
      expect(find.text('Equity'), findsOneWidget);
      // Bank as a whole keeps its alert level.
      expect(find.byKey(const Key('sms-balance-alert-field')), findsOneWidget);

      await tester.tap(find.text('BK').first); // the tab, not the row chip
      await _settle(tester);

      // Only BK's lines and SMS balance (6,000, not Bank's 10,000): its
      // unmatched −2,000 leaves 8,000 unexplained. Alerts are kept per
      // group, so there is no alert field.
      expect(find.text('BK · to Jane'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('sms-balance-unexplained')),
          matching: find.text('8,000'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('10,000'), findsNothing);
      expect(find.text('Equity'), findsNothing);
      expect(find.byKey(const Key('sms-balance-alert-field')), findsNothing);

      // Closing the gap posts on BK's own account, and says so.
      await tester.tap(find.byKey(const Key('sms-balance-adjust')));
      await _settle(tester);
      await tester.tap(find.text('Owner added money'));
      await _settle(tester);
      final entry = ledger.entries.single;
      expect(_posted(entry), [('1021', 8000, 0), ('3010', 0, 8000)]);
      expectMessage(
        tester,
        'Entry created & matched',
        detail: 'Owner added money — 8,000 on BK (${entry.ref})',
      );
    });

    testWidgets('a user who may not see balances gets no check', (
      tester,
    ) async {
      await _pump(
        tester,
        _Ledger({'1020': const []}),
        balances: _FakeBalances(null),
      );
      expect(find.text('Bank SMS balance check'), findsNothing);
      expect(find.textContaining('from bank SMS'), findsNothing);
    });
  });
}
