"""1.4.7: the owner of a loopback speech/translation server is checked on the connected socket
itself (the socket that accepted this very connection), before a single byte is written.
A look-up of the port's listener before connecting decides nothing any more: the listener can
change between that look-up and the connection. Imports only online_provider (no Qt)."""
import http.client
import http.server
import os
import socket
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

import online_provider
from online_provider import api_request, list_models, peer_owners, require_own_peer

HOME, V6HOME = '0100007F', '0' * 24 + '01000000'
MAPPED = '0' * 16 + 'FFFF0000' + '0100007F'


def row(local, local_port, remote, remote_port, state, uid):
    return (f'   0: {local}:{local_port:04X} {remote}:{remote_port:04X} {state} 00000000:00000000 '
            f'00:00000000 00000000 {uid:5d}        0 4242 1\n')


def proc(folder, tcp='', tcp6=''):
    header = '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n'
    (Path(folder) / 'tcp').write_text(header + tcp)
    (Path(folder) / 'tcp6').write_text(header + tcp6)
    return folder


def connected(ours, theirs):
    sock = Mock()
    sock.getsockname.return_value, sock.getpeername.return_value = ours, theirs
    return sock


class PeerOwnerTests(unittest.TestCase):
    def test_owner_is_read_for_this_exact_connection(self):
        mine, other = 1000, 1001
        with tempfile.TemporaryDirectory() as folder:
            proc(folder,
                 tcp=row(HOME, 8080, HOME, 40000, '01', other)        # another connection's server end
                 + row(HOME, 40001, HOME, 8080, '01', mine)           # our own client socket
                 + row(HOME, 8080, HOME, 40001, '06', 0)              # TIME_WAIT leftovers have no owner
                 + row(HOME, 8080, '00000000', 0, '0A', other)        # whoever listens now
                 + row(HOME, 8080, HOME, 40004, '03', other),         # SYN_RECV: the listener's owner
                 tcp6=row(MAPPED, 8080, MAPPED, 40002, '01', other)   # a v6 server end of a v4 connection
                 + row(V6HOME, 8080, V6HOME, 40003, '01', mine))
            self.assertEqual(peer_owners(connected(('127.0.0.1', 40001), ('127.0.0.1', 8080)), folder), [])
            self.assertEqual(peer_owners(connected(('127.0.0.1', 40000), ('127.0.0.1', 8080)), folder), [other])
            self.assertEqual(peer_owners(connected(('127.0.0.1', 40002), ('127.0.0.1', 8080)), folder), [other])
            self.assertEqual(peer_owners(connected(('127.0.0.1', 40004), ('127.0.0.1', 8080)), folder), [other])
            self.assertEqual(peer_owners(connected(('::1', 40003, 0, 0), ('::1', 8080, 0, 0)), folder), [mine])
            self.assertEqual(peer_owners(connected(('192.168.0.2', 40000), ('192.168.0.1', 8080)), folder), [])

    def test_a_self_connected_socket_has_no_peer(self):
        # no listener, ephemeral port == target port: the kernel connects the socket to itself
        with tempfile.TemporaryDirectory() as folder:
            proc(folder, tcp=row(HOME, 8080, HOME, 8080, '01', os.getuid()))
            self.assertEqual(peer_owners(connected(('127.0.0.1', 8080), ('127.0.0.1', 8080)), folder), [])

    def test_a_real_self_connected_socket_is_refused(self):
        with socket.socket() as probe:
            probe.bind(('127.0.0.1', 0))
            port = probe.getsockname()[1]
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', port))
            try:
                sock.connect(('127.0.0.1', port))   # TCP simultaneous open with itself
            except OSError:
                self.skipTest('this kernel did not connect the socket to itself')
            self.assertEqual(peer_owners(sock), [])
            with patch('online_provider.time.sleep'):
                self.assertRaisesRegex(ValueError, 'Nothing sent', require_own_peer, sock)

    def test_require_own_peer_fails_closed(self):
        sock = connected(('127.0.0.1', 40000), ('127.0.0.1', 8080))
        mine, other = os.getuid(), os.getuid() + 1
        for owners, allowed in (([mine], True), ([], False), ([other], False), ([mine, other], False),
                                ([0], False)):   # own uid only: no system-service exception
            with self.subTest(owners=owners), patch('online_provider.peer_owners', return_value=owners), \
                    patch('online_provider.time.sleep'):
                if allowed:
                    require_own_peer(sock)
                else:
                    self.assertRaisesRegex(ValueError, 'Nothing sent', require_own_peer, sock)

    def test_real_connection_to_an_own_listener_is_confirmed(self):
        with socket.socket() as listener:
            listener.bind(('127.0.0.1', 0))
            listener.listen(1)
            with socket.create_connection(listener.getsockname()) as client:
                self.assertEqual(peer_owners(client), [os.getuid()])
                require_own_peer(client)


class CheckedSendTests(unittest.TestCase):
    """A raw loopback server that records every byte it receives."""

    def serve(self):
        received = []
        listener = socket.socket()
        listener.bind(('127.0.0.1', 0))
        listener.listen(4)
        listener.settimeout(0.2)
        stop = threading.Event()

        def run():
            while not stop.is_set():
                try:
                    client, _ = listener.accept()
                except OSError:
                    continue
                with client:
                    client.settimeout(0.5)
                    try:
                        data = client.recv(65536)
                    except OSError:
                        continue
                    if data:   # a checked-and-dropped connection sends nothing
                        received.append(data)
                        body = b'{"data":[{"id":"local-model"}]}'
                        client.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: %d\r\nConnection: close\r\n\r\n'
                                       % len(body) + body)
        thread = threading.Thread(target=run, daemon=True)
        thread.start()
        self.addCleanup(lambda: (stop.set(), thread.join(1), listener.close()))
        return f'http://127.0.0.1:{listener.getsockname()[1]}', received

    def test_listener_change_after_a_check_gets_nothing(self):
        # Whoever listened when a port look-up ran no longer matters: only the other end of the
        # connection the token and text would travel over counts (here: another account's).
        endpoint, received = self.serve()
        with patch('online_provider.loopback_owned_by_user', return_value=True), \
                patch('online_provider.peer_owners', return_value=[os.getuid() + 1]), \
                patch('online_provider.time.sleep'):
            with self.assertRaisesRegex(ValueError, 'Nothing sent'):
                list_models(endpoint, 'secret-token')
            with self.assertRaisesRegex(ValueError, 'Nothing sent'):
                api_request(endpoint, '/audio/speech', 'secret-token', {'input': 'private page text'})
        self.assertEqual(received, [])

    def test_token_goes_only_over_a_checked_connection(self):
        endpoint, received = self.serve()
        checked = []
        real = online_provider.require_own_peer

        def check(sock, *args, **kwargs):
            checked.append(list(received))   # what the server had got when the check ran
            return real(sock, *args, **kwargs)
        with patch('online_provider.require_own_peer', side_effect=check):
            self.assertEqual(list_models(endpoint, 'secret-token'), ['local-model'])
        self.assertEqual(checked, [[]])   # checked once, before the server got a byte
        self.assertEqual(len(received), 1)
        self.assertIn(b'Authorization: Bearer secret-token', received[0])

    def test_connection_is_opened_and_checked_before_the_request_is_built(self):
        endpoint, received = self.serve()
        port = int(endpoint.rsplit(':', 1)[1])
        for cls in (online_provider.OwnedHTTPConnection, online_provider.OwnedHTTPSConnection):
            with self.subTest(cls=cls.__name__), \
                    patch('online_provider.require_own_peer', side_effect=ValueError('Nothing sent: refused')) as check:
                connection = cls('127.0.0.1', port, timeout=2)
                with self.assertRaisesRegex(ValueError, 'Nothing sent'):
                    connection.putrequest('GET', '/v1/models')
                check.assert_called_once()
                self.assertIsNone(connection.sock)
        self.assertEqual(received, [])

    def test_non_loopback_hosts_are_never_dialled_by_the_checked_transport(self):
        with patch('online_provider.socket.create_connection') as dial:
            with self.assertRaises(OSError):
                online_provider.connect_owned(('example.org', 80), 1)
        dial.assert_not_called()


if __name__ == '__main__':
    unittest.main()
