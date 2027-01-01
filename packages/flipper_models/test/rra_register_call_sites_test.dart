import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// flutter test --no-pub test/rra_register_call_sites_test.dart
//
// Products, imports, purchases and bulk add all register through the two
// `addVariant` mixins. Both must pass `trackRegState: true`, or an RRA
// outage leaves a half-registered item again (the PostHog bug): lcov cannot
// see a named argument, so only this test notices it gone. Hotel rooms must
// stay untracked, with their old retries and rollback. What tracking does is
// tested in rra_register_resume_test.dart.

/// The argument list of every `registerVariantWithRraForAdd(...)` call in
/// [path].
List<String> _registrationCalls(String path) {
  final source = File(path).readAsStringSync();
  final calls = <String>[];
  const call = 'registerVariantWithRraForAdd(';
  var from = source.indexOf(call);
  while (from >= 0) {
    var depth = 0;
    var end = from + call.length - 1;
    for (; end < source.length; end++) {
      final c = source[end];
      if (c == '(') depth++;
      if (c == ')' && --depth == 0) break;
    }
    calls.add(source.substring(from + call.length, end));
    from = source.indexOf(call, end);
  }
  return calls;
}

void main() {
  for (final path in [
    'lib/sync/capella/mixins/variant_mixin.dart',
    'lib/sync/mixins/variant_mixin.dart',
  ]) {
    test('$path registers with tracking on', () {
      final calls = _registrationCalls(path);
      expect(calls, hasLength(1));
      expect(
        calls.single.replaceAll(RegExp(r'\s'), ''),
        contains('trackRegState:true,'),
      );
    });
  }

  test('hotel rooms stay untracked', () {
    final calls = _registrationCalls(
      'lib/services/hotel_room_rra_service.dart',
    );
    expect(calls, hasLength(1));
    expect(calls.single, isNot(contains('trackRegState')));
  });

  test('the parser sees a dropped argument', () {
    final dir = Directory.systemTemp.createTempSync('rra_call_sites');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/m.dart')
      ..writeAsStringSync(
        'f() => registerVariantWithRraForAdd(a: g(1), trackRegState: true);\n'
        'h() => registerVariantWithRraForAdd(a: g(2));\n',
      );
    final calls = _registrationCalls(file.path);
    expect(calls, ['a: g(1), trackRegState: true', 'a: g(2)']);
  });
}
