import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_narrator/ask_ai.dart';
import 'package:maprisma_narrator/loopback_owner.dart';

const _header =
    '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n';
const _v4Any = '00000000:0000';
const _v6Any = '00000000000000000000000000000000:0000';

/// Fake /proc/net with rows (local, remote, state, uid).
String _proc(
  List<(String, String, String, int)> tcp, [
  List<(String, String, String, int)> tcp6 = const [],
]) {
  final dir = Directory.systemTemp.createTempSync('narrator-proc');
  addTearDown(() => dir.deleteSync(recursive: true));
  String table(List<(String, String, String, int)> rows) =>
      _header +
      rows
          .map(
            (r) =>
                '   0: ${r.$1} ${r.$2} ${r.$3} 00000000:00000000 00:00000000 00000000 ${r.$4}        0 4242 1\n',
          )
          .join();
  File('${dir.path}/tcp').writeAsStringSync(table(tcp));
  File('${dir.path}/tcp6').writeAsStringSync(table(tcp6));
  return dir.path;
}

/// A loopback HTTP server that records every request it gets.
Future<(HttpServer, List<String>)> _server() async {
  final seen = <String>[];
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(server.close);
  server.listen((req) {
    seen.add(req.uri.path);
    req.response
      ..headers.contentType = ContentType.json
      ..write(
        jsonEncode({
          'data': [
            {'id': 'qwen2.5-7b'},
          ],
          'choices': [
            {
              'message': {'content': 'Use Kokoro.'},
            },
          ],
        }),
      );
    req.response.close();
  });
  return (server, seen);
}

void main() {
  test('every listener on the loopback port must be this user\'s', () {
    // 127.0.0.1:8080 (0x1F90) owned by 1000.
    var proc = _proc([('0100007F:1F90', _v4Any, '0A', 1000)]);
    expect(loopbackPortOwned(8080, procNet: proc, uid: 1000), isTrue);
    expect(loopbackPortOwned(8080, procNet: proc, uid: 1001), isFalse);
    expect(loopbackPortOwned(8081, procNet: proc, uid: 1000), isFalse);
    // No system-service exception: a root listener is not ours either.
    proc = _proc([('0100007F:1F90', _v4Any, '0A', 0)]);
    expect(loopbackPortOwned(8080, procNet: proc, uid: 1000), isFalse);
    // A connection on that port is no listener.
    proc = _proc([('0100007F:1F90', '0100007F:D431', '01', 1000)]);
    expect(loopbackPortOwned(8080, procNet: proc, uid: 1000), isFalse);
    // ::1 in tcp6 counts; another user's dual-stack wildcard vetoes our own listener.
    proc = _proc([], [
      ('00000000000000000000000001000000:1F90', _v6Any, '0A', 1000),
    ]);
    expect(loopbackPortOwned(8080, procNet: proc, uid: 1000), isTrue);
    proc = _proc(
      [('0100007F:1F90', _v4Any, '0A', 1000)],
      [('00000000000000000000000000000000:1F90', _v6Any, '0A', 1001)],
    );
    expect(loopbackPortOwned(8080, procNet: proc, uid: 1000), isFalse);
    proc = _proc([
      ('00000000:1F90', _v4Any, '0A', 1001),
      ('0100007F:1F90', _v4Any, '0A', 1000),
    ]);
    expect(loopbackPortOwned(8080, procNet: proc, uid: 1000), isFalse);
    // A listener on another address (10.0.0.1) does not take loopback connections.
    proc = _proc([
      ('0100000A:1F90', _v4Any, '0A', 1001),
      ('0100007F:1F90', _v4Any, '0A', 1000),
    ]);
    expect(loopbackPortOwned(8080, procNet: proc, uid: 1000), isTrue);
    expect(
      loopbackPortOwned(8080, procNet: '/nonexistent', uid: 1000),
      isFalse,
    );
  });

  test('rows of a big-endian kernel read like little-endian ones', () {
    // 127.0.0.1 and ::ffff:127.0.0.1 as a big-endian kernel writes them.
    expect(procHexAsLittleEndian('7F000001', host: Endian.big), '0100007F');
    expect(
      procHexAsLittleEndian('00000000000000000000FFFF7F000001', host: Endian.big),
      '0000000000000000FFFF00000100007F',
    );
    expect(procHexAsLittleEndian('0100007F', host: Endian.little), '0100007F');
  });

  String hexPort(int port) => port.toRadixString(16).toUpperCase().padLeft(4, '0');

  test('the owner is read for this exact connection only', () {
    final lo = InternetAddress.loopbackIPv4;
    // We are 127.0.0.1:50000 (0xC350), the server 127.0.0.1:8080 (0x1F90).
    final proc = _proc(
      [
        ('0100007F:1F90', '0100007F:C351', '01', 1001), // another connection's server end
        ('0100007F:C350', '0100007F:1F90', '01', 1002), // our own client socket
        ('0100007F:1F90', '0100007F:C350', '06', 0), // TIME_WAIT leftovers have no owner
        ('0100007F:1F90', _v4Any, '0A', 1003), // whoever listens now
        ('0100007F:1F90', '0100007F:C350', '01', 1000), // the server end of our connection
        ('0100007F:1F90', '0100007F:C352', '03', 1004), // SYN_RECV: the listener's owner
      ],
      [
        // a dual-stack server lists an IPv4 client IPv4-mapped in tcp6
        (
          '0000000000000000FFFF00000100007F:1F90',
          '0000000000000000FFFF00000100007F:C353',
          '01',
          1005,
        ),
      ],
    );
    expect(acceptingOwners(8080, lo, 50000, procNet: proc), [1000]);
    expect(acceptingOwners(8080, lo, 50001, procNet: proc), [1001]);
    expect(acceptingOwners(8080, lo, 50002, procNet: proc), [1004]);
    expect(acceptingOwners(8080, lo, 50003, procNet: proc), [1005]);
    expect(acceptingOwners(8080, lo, 50009, procNet: proc), isEmpty);
    expect(acceptingOwners(8081, lo, 50000, procNet: proc), isEmpty);
    expect(acceptingOwners(8080, lo, 50000, procNet: '/nonexistent'), isNull);
  });

  test('a connected socket passes only when every accepting socket is this user\'s', () async {
    final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(listener.close);
    final received = <int>[];
    listener.listen((s) => s.listen(received.addAll));
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, listener.port);
    addTearDown(socket.destroy);
    final server = '0100007F:${hexPort(listener.port)}';
    final client = '0100007F:${hexPort(socket.port)}';
    String rows(List<(String, int)> accepted) => _proc([
      (server, _v4Any, '0A', 4242), // the listener the first filter saw is ours ...
      for (final (state, uid) in accepted) (server, client, state, uid),
    ]);
    Future<void> check(String proc) =>
        checkLoopbackPeer(socket, listener.port, procNet: proc, uid: 4242, tries: 2);
    // ... but the socket that accepted this connection decides.
    await check(rows([('01', 4242)]));
    await check(rows([('03', 4242)]));
    for (final accepted in [
      <(String, int)>[('01', 4243)], // a replacement listener of another account
      [('01', 4242), ('01', 4243)], // mixed owners: every one must be ours
      [('01', 0)], // own uid only, no system-service exception
      [('06', 4242)], // TIME_WAIT is no owner
      <(String, int)>[], // not listed: fails closed
    ]) {
      await expectLater(
        check(rows(accepted)),
        throwsA(isA<LoopbackNotOwned>()),
        reason: '$accepted',
      );
    }
    // the real tables: this process's own listener passes, any other uid is refused
    await checkLoopbackPeer(socket, listener.port);
    await expectLater(
      checkLoopbackPeer(socket, listener.port, uid: currentUid()! + 1),
      throwsA(isA<LoopbackNotOwned>()),
    );
    // a socket checked against another port is refused
    await expectLater(
      checkLoopbackPeer(socket, listener.port + 1, tries: 1),
      throwsA(isA<LoopbackNotOwned>()),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(received, isEmpty);
  });

  test('a socket connected to itself is no server', () async {
    // a free port, then a connection from that port to itself (TCP simultaneous open)
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = probe.port;
    await probe.close();
    final Socket self;
    try {
      self = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        sourceAddress: InternetAddress.loopbackIPv4,
        sourcePort: port,
      );
    } on SocketException {
      markTestSkipped('this kernel did not connect the socket to itself');
      return;
    }
    addTearDown(self.destroy);
    await expectLater(
      checkLoopbackPeer(self, port, tries: 1),
      throwsA(isA<LoopbackNotOwned>()),
    );
  });

  test('a real local server of this user is accepted, a foreign end is closed unsent', () async {
    final (server, seen) = await _server();
    expect(currentUid(), isNotNull);
    expect(loopbackPortOwned(server.port), isTrue);
    final task = await ownedLoopbackConnection(server.port);
    (await task.socket).destroy();
    await expectLater(
      ownedLoopbackConnection(
        server.port,
        uid: currentUid()! + 1,
      ).then((t) => t.socket),
      throwsA(isA<LoopbackNotOwned>()),
    );
    expect(seen, isEmpty);
  });

  test('Ask AI neither probes nor asks another user\'s server', () async {
    final (server, seen) = await _server();
    final port = server.port.toRadixString(16).toUpperCase().padLeft(4, '0');
    final foreign = _proc([
      ('0100007F:$port', _v4Any, '0A', currentUid()! + 1),
    ]);
    final runner = SystemNarratorAskRunner(
      home: Directory.systemTemp.path,
      environment: const {},
      llamaPort: server.port,
      ollamaPort: 0,
      lmStudioPort: 0,
      procNet: foreign,
    );
    expect(await runner.probeLocalServers(), isEmpty);
    await expectLater(
      runner.ask(
        helperId: 'llama:qwen2.5-7b',
        helperName: 'llama.cpp',
        userPrompt: 'Which voice?',
        languageCode: 'en',
      ),
      throwsA(
        isA<NarratorAiError>().having(
          (e) => e.message,
          'message',
          startsWith('Nothing sent'),
        ),
      ),
    );
    // Listener ours, but the connected socket's server end is not: closed before HTTP.
    final ownListener = _proc([('0100007F:$port', _v4Any, '0A', 4242)]);
    final mixed = SystemNarratorAskRunner(
      home: Directory.systemTemp.path,
      environment: const {},
      llamaPort: server.port,
      ollamaPort: 0,
      lmStudioPort: 0,
      procNet: ownListener,
      uid: 4242,
    );
    await expectLater(
      mixed.ask(
        helperId: 'llama:qwen2.5-7b',
        helperName: 'llama.cpp',
        userPrompt: 'Which voice?',
        languageCode: 'en',
      ),
      throwsA(
        isA<NarratorAiError>().having(
          (e) => e.message,
          'message',
          startsWith('Nothing sent'),
        ),
      ),
    );
    expect(seen, isEmpty);
    // Our own server with the real tables: asked normally.
    final own = SystemNarratorAskRunner(
      home: Directory.systemTemp.path,
      environment: const {},
      llamaPort: server.port,
      ollamaPort: 0,
      lmStudioPort: 0,
    );
    final detected = await own.probeLocalServers();
    expect(detected.single.models, ['qwen2.5-7b']);
    expect(seen, ['/v1/models']);
  });
}
