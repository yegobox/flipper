import 'package:flipper_models/helpers/login_pin_lookup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late int remoteCalls;

  setUp(() => remoteCalls = 0);

  Future<String?> remote(String? value) async {
    remoteCalls++;
    return value;
  }

  group('lookupLoginPin', () {
    test('localOnly never touches the network, even on a cache miss', () async {
      final result = await lookupLoginPin<String>(
        localOnly: true,
        findLocal: () async => null,
        fetchRemote: () => remote('from-server'),
      );

      expect(result, isNull);
      expect(remoteCalls, 0);
    });

    test('localOnly returns the cached PIN', () async {
      final result = await lookupLoginPin<String>(
        localOnly: true,
        findLocal: () async => 'cached',
        fetchRemote: () => remote('from-server'),
      );

      expect(result, 'cached');
      expect(remoteCalls, 0);
    });

    test('a cache hit skips the server', () async {
      final result = await lookupLoginPin<String>(
        localOnly: false,
        findLocal: () async => 'cached',
        fetchRemote: () => remote('from-server'),
      );

      expect(result, 'cached');
      expect(remoteCalls, 0);
    });

    test('a cache miss asks the server', () async {
      final result = await lookupLoginPin<String>(
        localOnly: false,
        findLocal: () async => null,
        fetchRemote: () => remote('from-server'),
      );

      expect(result, 'from-server');
      expect(remoteCalls, 1);
    });

    test('a server failure falls back to a PIN cached meanwhile', () async {
      var reads = 0;
      final result = await lookupLoginPin<String>(
        localOnly: false,
        findLocal: () async => reads++ == 0 ? null : 'cached',
        fetchRemote: () async => throw StateError('offline'),
      );

      expect(result, 'cached');
    });

    test('a server failure with nothing cached is rethrown', () async {
      final failure = StateError('needs signup');
      await expectLater(
        lookupLoginPin<String>(
          localOnly: false,
          findLocal: () async => null,
          fetchRemote: () async => throw failure,
        ),
        throwsA(same(failure)),
      );
    });
  });
}
