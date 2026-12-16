import 'dart:async';
import 'dart:io';

import 'package:flipper_dashboard/services/stored_receipt_loader.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// flutter test test/services/stored_receipt_loader_test.dart

ITransaction _sale() => ITransaction(
  branchId: 'b1',
  status: 'completed',
  transactionType: 'sale',
  paymentType: 'Cash',
  subTotal: 4000,
  cashReceived: 4000,
  customerChangeDue: 0,
  updatedAt: DateTime.utc(2026, 12, 16),
  isIncome: true,
  isExpense: false,
  agentId: 'c1',
  receiptFileName: 'receipt-old.pdf',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('stored_receipt_test');
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('a download that never answers gives up within the budget', () async {
    final never = Completer<void>();
    final loader = StoredReceiptLoader(
      download: ({required branchId, required name, required dest}) =>
          never.future,
      tempDir: () async => temp,
      remoteBudget: const Duration(milliseconds: 50),
    );

    final watch = Stopwatch()..start();
    final stored = await loader.load(_sale());
    watch.stop();

    // null lets Print build a copy on the device right away.
    expect(stored, isNull);
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('a download that answers in time returns the signed PDF', () async {
    final loader = StoredReceiptLoader(
      download: ({required branchId, required name, required dest}) async {
        expect(branchId, 'b1');
        expect(name, 'receipt-old.pdf');
        await dest.writeAsBytes([0x25, 0x50, 0x44, 0x46]);
      },
      tempDir: () async => temp,
    );

    final stored = await loader.load(_sale());

    expect(stored, isNotNull);
    expect(stored!.bytes, [0x25, 0x50, 0x44, 0x46]);
  });

  test('a second tap joins the running download instead of starting '
      'another writer, and a late success serves the next tap', () async {
    final first = Completer<void>();
    final dests = <String>[];
    final loader = StoredReceiptLoader(
      download: ({required branchId, required name, required dest}) async {
        dests.add(dest.path);
        await first.future;
        await dest.writeAsBytes([0x25, 0x50, 0x44, 0x46]);
      },
      tempDir: () async => temp,
      remoteBudget: const Duration(milliseconds: 50),
    );

    // Two taps while R2 is slow: both give up, one download runs.
    expect(await loader.load(_sale()), isNull);
    expect(await loader.load(_sale()), isNull);
    expect(dests, hasLength(1));
    // It writes to a name of its own, never to the path readers open.
    expect(dests.single, isNot('${temp.path}/receipt-old.pdf'));

    first.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    // The late download is published and the next tap reads it without
    // asking R2 again.
    final stored = await loader.load(_sale());
    expect(stored, isNotNull);
    expect(stored!.bytes, [0x25, 0x50, 0x44, 0x46]);
    expect(stored.localPath, '${temp.path}/receipt-old.pdf');
    expect(dests, hasLength(1));
    expect(temp.listSync().map((e) => e.path), [
      '${temp.path}/receipt-old.pdf',
    ]);
  });

  test('taps waiting together share one download', () async {
    var calls = 0;
    final gate = Completer<void>();
    final loader = StoredReceiptLoader(
      download: ({required branchId, required name, required dest}) async {
        calls++;
        await gate.future;
        await dest.writeAsBytes([1, 2, 3]);
      },
      tempDir: () async => temp,
    );

    final a = loader.load(_sale());
    final b = StoredReceiptLoader(
      download: ({required branchId, required name, required dest}) async {
        calls++;
      },
      tempDir: () async => temp,
    ).load(_sale());
    await Future<void>.delayed(const Duration(milliseconds: 10));
    gate.complete();

    expect((await a)!.bytes, [1, 2, 3]);
    expect((await b)!.bytes, [1, 2, 3]);
    expect(calls, 1);
  });

  test('a download that failed after the budget lets the next tap retry, '
      'leaving no partial file', () async {
    final first = Completer<void>();
    var calls = 0;
    final loader = StoredReceiptLoader(
      download: ({required branchId, required name, required dest}) async {
        calls++;
        if (calls == 1) {
          await dest.writeAsBytes([9]);
          await first.future;
          throw const SocketException('stalled');
        }
        await dest.writeAsBytes([0x25, 0x50]);
      },
      tempDir: () async => temp,
      remoteBudget: const Duration(milliseconds: 50),
    );

    expect(await loader.load(_sale()), isNull);
    first.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(temp.listSync(), isEmpty);

    final stored = await loader.load(_sale());
    expect(stored!.bytes, [0x25, 0x50]);
    expect(calls, 2);
  });
}
