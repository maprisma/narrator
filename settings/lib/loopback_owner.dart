/// Who listens on a loopback TCP port (Linux `/proc/net/tcp` and `tcp6`), so Ask AI and the
/// local server detection only talk to a model server that belongs to this user, never to
/// another user's program waiting on the same port. The same rule as the reader's
/// `online_provider.py`.
///
/// The guard is [checkLoopbackPeer], bound to the connection itself: after connecting and
/// before the first byte it looks up the socket that accepted this very connection
/// ([acceptingOwners]); every one found must be this user's. [loopbackPortOwned] is only a
/// first filter before connecting (the listener can change between that look-up and a
/// connection; a replacement listener is caught by the check on the connection).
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
/// A first filter before connecting (nothing is sent on this answer); the guard before the
/// first byte is [checkLoopbackPeer] on the connected socket.
bool loopbackPortOwned(int port, {String procNet = '/proc/net', int? uid}) {
  final mine = uid ?? currentUid();
  final found = loopbackListeners(port, procNet: procNet);
  if (mine == null || found == null || found.isEmpty) return false;
  return found.every((owner) => owner == mine);
}

// --- the socket that accepted one connection -------------------------------------------

/// States of the server side of one loopback connection in `/proc/net/tcp(6)` that carry
/// the owner of the listener that took it: `01` ESTABLISHED (the kernel copies the
/// listener's owner into the socket it accepts) and `03` SYN_RECV (printed with the
/// listener's owner). LISTEN (`0A`) and TIME_WAIT (`06`, uid 0) never count.
const Set<String> _acceptedStates = {'01', '03'};

/// Polls for the kernel to list the accepted side (it is listed at once): 25 × 20 ms.
const int loopbackPeerTries = 25;

/// [address] as `/proc/net/tcp` (little-endian spelling, [procHexAsLittleEndian]) writes an
/// IPv4 address; an IPv4-mapped IPv6 address as its IPv4 address. Null for anything else.
String? _procV4Hex(InternetAddress address) {
  var raw = address.rawAddress.toList();
  if (raw.length == 16 &&
      raw.take(10).every((b) => b == 0) &&
      raw[10] == 0xff &&
      raw[11] == 0xff) {
    raw = raw.sublist(12);
  }
  if (raw.length != 4) return null;
  return raw.reversed
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();
}

/// The owners (uids) of the sockets that accepted the loopback connection from
/// [peerAddress]:[peerPort] (our socket's own address and port) to `127.0.0.1:`[port]: the
/// server side of exactly that connection (its local end `127.0.0.1:`[port], its remote end
/// our address and port), so the owner of whichever listener took it, not of a listener
/// seen earlier. `[]`: not listed (yet); `null`: cannot be told (tables unreadable).
List<int>? acceptingOwners(
  int port,
  InternetAddress peerAddress,
  int peerPort, {
  String procNet = '/proc/net',
}) {
  final rows = _rows(procNet);
  if (rows == null) return null;
  final ours = _procV4Hex(peerAddress);
  if (ours == null) return const [];
  return [
    for (final r in rows)
      if (_acceptedStates.contains(r.state) &&
          r.port == port &&
          r.remotePort == peerPort &&
          _is127001(r.table, r.address) &&
          r.remote == (r.table == 'tcp' ? ours : '$_v6Mapped$ours'))
        r.uid,
  ];
}

/// Refused: the local server is not this user's (or its owner cannot be told), nothing
/// was sent.
final class LoopbackNotOwned implements Exception {
  LoopbackNotOwned(this.port);
  final int port;

  @override
  String toString() =>
      'Nothing sent: no server of yours listens on 127.0.0.1:$port.';
}

/// On a connected [socket] to `127.0.0.1:`[port], before any byte is sent: the socket that
/// accepted this very connection ([acceptingOwners]) is found and every one found belongs
/// to this user (Narrator's rule: own uid only, no system-service exception). Throws
/// [LoopbackNotOwned] otherwise, also when it cannot be told (fails closed). Binds the check
/// to the listener that answers, not to one that listened on the port before.
Future<void> checkLoopbackPeer(
  Socket socket,
  int port, {
  String procNet = '/proc/net',
  int? uid,
  int tries = loopbackPeerTries,
  Duration pause = const Duration(milliseconds: 20),
}) async {
  final InternetAddress ours;
  final int ourPort;
  try {
    final host = InternetAddress.loopbackIPv4.rawAddress;
    final peer = socket.remoteAddress.rawAddress;
    if (socket.remotePort != port ||
        peer.length != host.length ||
        !Iterable<int>.generate(host.length).every((i) => peer[i] == host[i])) {
      throw LoopbackNotOwned(port);
    }
    ours = socket.address;
    ourPort = socket.port;
  } on SocketException {
    throw LoopbackNotOwned(port);
  }
  // a socket connected to itself (no listener, ephemeral port == [port]) has no peer
  if (ourPort == port && _procV4Hex(ours) == '0100007F') {
    throw LoopbackNotOwned(port);
  }
  final mine = uid ?? currentUid();
  if (mine == null) throw LoopbackNotOwned(port);
  List<int>? owners = const [];
  for (var i = 0; i < tries; i++) {
    owners = acceptingOwners(port, ours, ourPort, procNet: procNet);
    if (owners == null || owners.isNotEmpty) break;
    await Future<void>.delayed(pause);
  }
  if (owners == null || owners.isEmpty || owners.any((owner) => owner != mine)) {
    throw LoopbackNotOwned(port);
  }
}

/// For [HttpClient.connectionFactory]: connects to `127.0.0.1:[port]` only and hands the
/// socket to HTTP only after [checkLoopbackPeer] passed on exactly that connection; a
/// refused socket is destroyed unused (nothing was written to it).
Future<ConnectionTask<Socket>> ownedLoopbackConnection(
  int port, {
  String procNet = '/proc/net',
  int? uid,
  int tries = loopbackPeerTries,
}) async {
  final task = await Socket.startConnect(InternetAddress.loopbackIPv4, port);
  Future<Socket> verified() async {
    final socket = await task.socket;
    try {
      await checkLoopbackPeer(
        socket,
        port,
        procNet: procNet,
        uid: uid,
        tries: tries,
      );
    } on Object {
      socket.destroy();
      rethrow;
    }
    return socket;
  }

  return ConnectionTask.fromSocket(verified(), task.cancel);
}
