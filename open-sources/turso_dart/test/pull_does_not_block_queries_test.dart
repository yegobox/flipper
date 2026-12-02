import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:turso_dart/isolate.dart';

/// A pull waits on Turso Cloud for as long as the network takes. It used to
/// run as a blocking call on the one isolate that serves every query, so a
/// slow link froze all local reads (Tax Settings spun forever on a Mac whose
/// replica was pulling from a far-away region). These tests stand in a server
/// that never answers and check the database keeps working meanwhile.
void main() {
  late Directory dir;
  late ServerSocket server;
  late Completer<void> pullReachedServer;
  final heldSockets = <Socket>[];
  var stall = false;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('turso_pull_test');
    pullReachedServer = Completer<void>();
    heldSockets.clear();
    stall = false;
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((socket) {
      if (stall) {
        // Never answered: a stalled network.
        heldSockets.add(socket);
        socket.listen((_) {}, onError: (_) {});
        if (!pullReachedServer.isCompleted) pullReachedServer.complete();
        return;
      }
      // Anything before the pull under test: answer "nothing here".
      var answered = false;
      socket.listen(
        (_) {
          if (answered) return;
          answered = true;
          socket
            ..write(
              'HTTP/1.1 404 Not Found\r\n'
              'Content-Length: 0\r\nConnection: close\r\n\r\n',
            )
            ..close().ignore();
        },
        onError: (_) {},
      );
    });
  });

  tearDown(() async {
    for (final s in heldSockets) {
      s.destroy();
    }
    await server.close();
    await dir.delete(recursive: true);
  });

  Future<(Database, Connection)> open() async {
    final db = await connectSync(
      SyncDbConfig(
        '${dir.path}/replica.db',
        remoteUrl: 'http://127.0.0.1:${server.port}',
        authToken: 'test',
      ),
    );
    final conn = await db.connect();
    await conn.execute('CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)');
    await conn.execute("INSERT INTO t (v) VALUES ('before')");
    return (db, conn);
  }

  test('queries and transactions run while a pull waits on the network',
      () async {
    final (db, conn) = await open();
    stall = true;
    final pull = db.pull();
    unawaited(pull.then((_) {}, onError: (_) {}));
    await pullReachedServer.future.timeout(const Duration(seconds: 10));

    final rows = await conn
        .query('SELECT v FROM t')
        .timeout(const Duration(seconds: 5));
    expect(rows.single['v'], 'before');

    final tx = await conn.transaction().timeout(const Duration(seconds: 5));
    final insert = await tx.prepare("INSERT INTO t (v) VALUES ('during')");
    await insert.execute();
    await insert.dispose();
    await tx.commit().timeout(const Duration(seconds: 5));

    final after = await conn
        .query('SELECT count(*) AS n FROM t')
        .timeout(const Duration(seconds: 5));
    expect(after.single['n'], 2);
  });

  test('a connect during a pull waits for it without blocking queries', () async {
    final (db, conn) = await open();
    stall = true;
    final pull = db.pull();
    unawaited(pull.then((_) {}, onError: (_) {}));
    await pullReachedServer.future.timeout(const Duration(seconds: 10));

    var connected = false;
    final second = db.connect()..then((_) => connected = true).ignore();
    final rows = await conn
        .query('SELECT count(*) AS n FROM t')
        .timeout(const Duration(seconds: 5));
    expect(rows.single['n'], 1);
    expect(connected, isFalse);

    for (final socket in heldSockets) {
      socket.destroy();
    }
    await expectLater(pull, throwsA(isA<Exception>()));
    final other = await second.timeout(const Duration(seconds: 10));
    final viaOther = await other.query('SELECT count(*) AS n FROM t');
    expect(viaOther.single['n'], 1);
  });

  test('overlapping pulls share one download', () async {
    final (db, _) = await open();
    stall = true;
    final first = db.pull();
    final second = db.pull();
    for (final p in [first, second]) {
      unawaited(p.then((_) {}, onError: (_) {}));
    }
    await pullReachedServer.future.timeout(const Duration(seconds: 10));
    // Let a second download, if one were started, reach the server too.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(heldSockets, hasLength(1));
  });

  test('a pull that fails reports the error to every caller', () async {
    final (db, _) = await open();
    stall = true;
    final first = db.pull();
    final second = db.pull();
    await pullReachedServer.future.timeout(const Duration(seconds: 10));
    for (final socket in heldSockets) {
      socket.destroy();
    }
    await expectLater(first, throwsA(isA<Exception>()));
    await expectLater(second, throwsA(isA<Exception>()));
  });
}
