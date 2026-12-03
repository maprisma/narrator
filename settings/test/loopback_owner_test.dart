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

  test('the server end of the connected socket must be this user\'s', () {
    // We are 127.0.0.1:50000 (0xC350), the server 127.0.0.1:8080.
    var proc = _proc([
      ('0100007F:1F90', '0100007F:C350', '01', 1000), // server end
      ('0100007F:C350', '0100007F:1F90', '01', 1001), // our end
    ]);
    expect(
      loopbackConnectionOwned(
        localPort: 50000,
        serverPort: 8080,
        procNet: proc,
        uid: 1000,
      ),
      isTrue,
    );
    expect(
      loopbackConnectionOwned(
        localPort: 50000,
        serverPort: 8080,
        procNet: proc,
        uid: 1001,
      ),
      isFalse,
    );
    expect(
      loopbackConnectionOwned(
        localPort: 50001,
        serverPort: 8080,
        procNet: proc,
        uid: 1000,
      ),
      isFalse,
    );
    proc = _proc([('0100007F:1F90', '0100007F:C350', '0A', 1000)]);
    expect(
      loopbackConnectionOwned(
        localPort: 50000,
        serverPort: 8080,
        procNet: proc,
        uid: 1000,
      ),
      isFalse,
    );
    // A dual-stack server lists the IPv4 client IPv4-mapped in tcp6.
    proc = _proc([], [
      (
        '0000000000000000FFFF00000100007F:1F90',
        '0000000000000000FFFF00000100007F:C350',
        '01',
        1000,
      ),
    ]);
    expect(
      loopbackConnectionOwned(
        localPort: 50000,
        serverPort: 8080,
        procNet: proc,
        uid: 1000,
      ),
      isTrue,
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
