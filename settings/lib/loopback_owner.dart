/// Who listens on a loopback TCP port (Linux `/proc/net/tcp` and `tcp6`), so Ask AI and the
/// local server detection only talk to a model server that belongs to this user, never to
/// another user's program waiting on the same port. The same rule as the reader's
/// `online_provider.py`: every listener must be ours, and the server end of the connected
/// socket must be ours before the first HTTP byte.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

final int Function()? _getuid = Platform.isLinux
    ? DynamicLibrary.open('libc.so.6')
          .lookupFunction<Uint32 Function(), int Function()>('getuid')
    : null;

/// This process's uid, or `null` where it cannot be told.
int? currentUid() => _getuid?.call();

// /proc/net/tcp{,6} hex as Linux writes it on little-endian machines (x86, ARM); rows read on a
// big-endian machine are turned into this form first ([procHexAsLittleEndian]).
const _v6Mapped = '0000000000000000FFFF0000'; // ::ffff:x.x.x.x prefix in tcp6

typedef _Row = ({
  String table,
  String address,
  int port,
  String remote,
  int remotePort,
  String state,
  int uid,
});

/// The kernel writes each 32-bit word of an address in host byte order; this gives the
/// little-endian spelling the constants here use, whatever [host] is.
String procHexAsLittleEndian(String hex, {Endian? host}) {
  if ((host ?? Endian.host) == Endian.little || hex.length % 8 != 0) return hex;
  final out = StringBuffer();
  for (var word = 0; word < hex.length; word += 8) {
    for (var byte = word + 6; byte >= word; byte -= 2) {
      out.write(hex.substring(byte, byte + 2));
    }
  }
  return out.toString();
}

/// Every row of `/proc/net/tcp` and `tcp6`; `null` when neither table can be read.
List<_Row>? _rows(String procNet) {
  final rows = <_Row>[];
  var readAny = false;
  for (final name in const ['tcp', 'tcp6']) {
    final String text;
    try {
      text = File('$procNet/$name').readAsStringSync();
    } on FileSystemException {
      continue;
    }
    readAny = true;
    for (final line in const LineSplitter().convert(text).skip(1)) {
      final f = line.trim().split(RegExp(r'\s+'));
      if (f.length < 8) continue;
      final local = f[1].split(':');
      final remote = f[2].split(':');
      final uid = int.tryParse(f[7]);
      if (local.length != 2 || remote.length != 2 || uid == null) continue;
      final port = int.tryParse(local[1], radix: 16);
      final remotePort = int.tryParse(remote[1], radix: 16);
      if (port == null || remotePort == null) continue;
      rows.add((
        table: name,
        address: procHexAsLittleEndian(local[0].toUpperCase()),
        port: port,
        remote: procHexAsLittleEndian(remote[0].toUpperCase()),
        remotePort: remotePort,
        state: f[3].toUpperCase(),
        uid: uid,
      ));
    }
  }
  return readAny ? rows : null;
}

bool _isV4Loopback(String table, String address) => table == 'tcp'
    ? address.endsWith('7F')
    : address.startsWith(_v6Mapped) && address.endsWith('7F');

/// Exactly 127.0.0.1 (the only address we dial), plain or IPv4-mapped.
bool _is127001(String table, String address) =>
    table == 'tcp' ? address == '0100007F' : address == '${_v6Mapped}0100007F';

bool _reachableFromLoopback(String table, String address) => table == 'tcp'
    ? address == '00000000' || address.endsWith('7F')
    : address == '0' * 32 ||
          address == '${'0' * 24}01000000' ||
          _isV4Loopback(table, address);

/// The uids owning the sockets that listen on a loopback-reachable address on [port]
/// (`127.x`, `0.0.0.0`, `::1`, `::`, `::ffff:127.x`); `null` when the tables cannot be read.
List<int>? loopbackListeners(int port, {String procNet = '/proc/net'}) {
  final rows = _rows(procNet);
  if (rows == null) return null;
  return [
    for (final r in rows)
      if (r.state == '0A' &&
          r.port == port &&
          _reachableFromLoopback(r.table, r.address))
        r.uid,
  ];
}

/// Whether there is a listener on loopback [port] and every one belongs to this user.
/// Checked before connecting, so another user's server is never contacted.
bool loopbackPortOwned(int port, {String procNet = '/proc/net', int? uid}) {
  final mine = uid ?? currentUid();
  final found = loopbackListeners(port, procNet: procNet);
  if (mine == null || found == null || found.isEmpty) return false;
  return found.every((owner) => owner == mine);
}

/// Whether the server end of our connection `127.0.0.1:[localPort]` →
/// `127.0.0.1:[serverPort]` belongs to this user: the server's row has the two ends
/// swapped, is ESTABLISHED, and records the server socket's owner.
bool loopbackConnectionOwned({
  required int localPort,
  required int serverPort,
  String procNet = '/proc/net',
  int? uid,
}) {
  final mine = uid ?? currentUid();
  final rows = _rows(procNet);
  if (mine == null || rows == null) return false;
  return rows.any(
    (r) =>
        r.state == '01' &&
        r.port == serverPort &&
        r.remotePort == localPort &&
        _is127001(r.table, r.address) &&
        _is127001(r.table, r.remote) &&
        r.uid == mine,
  );
}

/// Refused: the local server is not this user's, nothing was sent.
final class LoopbackNotOwned implements Exception {
  LoopbackNotOwned(this.port);
  final int port;

  @override
  String toString() =>
      'Nothing sent: no server of yours listens on 127.0.0.1:$port.';
}

/// For [HttpClient.connectionFactory]: connects to `127.0.0.1:[port]` only and hands the
/// socket to HTTP only when this user owns the server's end of exactly that connection.
Future<ConnectionTask<Socket>> ownedLoopbackConnection(
  int port, {
  String procNet = '/proc/net',
  int? uid,
}) async {
  final task = await Socket.startConnect(InternetAddress.loopbackIPv4, port);
  Future<Socket> verified() async {
    final socket = await task.socket;
    try {
      // The server's row appears with the handshake; a short grace.
      for (var i = 0; i < 5; i++) {
        if (loopbackConnectionOwned(
          localPort: socket.port,
          serverPort: socket.remotePort,
          procNet: procNet,
          uid: uid,
        )) {
          return socket;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    } on Object {
      socket.destroy();
      rethrow;
    }
    socket.destroy();
    throw LoopbackNotOwned(port);
  }

  return ConnectionTask.fromSocket(verified(), task.cancel);
}
