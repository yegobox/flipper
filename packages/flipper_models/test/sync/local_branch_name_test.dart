import 'dart:async';

import 'package:flipper_models/sync/utils/stock_ditto_doc.dart';
import 'package:flutter_test/flutter_test.dart';

class _Item {
  _Item(this.value);
  final Map<String, dynamic> value;
}

class _Result {
  _Result(this.items);
  final List<_Item> items;
}

class _Store {
  _Store(this.run);
  final Future<_Result> Function() run;
  Future<_Result> execute(String q, {Map<String, dynamic>? arguments}) => run();
}

class _Ditto {
  _Ditto(Future<_Result> Function() run) : store = _Store(run);
  final _Store store;
}

void main() {
  test('reads the name from the local store', () async {
    final d = _Ditto(
      () async => _Result([
        _Item({'name': 'Demo Shop'}),
      ]),
    );
    expect(await localBranchName(d, 'a'), 'Demo Shop');
  });

  test('another business branch is absent: null at once, no fetch', () async {
    final d = _Ditto(() async => _Result([]));
    expect(await localBranchName(d, 'a'), isNull);
  });

  test('a failing read gives null', () async {
    final d = _Ditto(() async => throw StateError('boom'));
    expect(await localBranchName(d, 'a'), isNull);
  });

  test('a hanging read gives up and returns null', () async {
    final never = Completer<_Result>();
    final d = _Ditto(() => never.future);
    final sw = Stopwatch()..start();
    expect(
      await localBranchName(d, 'a', limit: const Duration(milliseconds: 50)),
      isNull,
    );
    expect(sw.elapsedMilliseconds, lessThan(1000));
  });
}
