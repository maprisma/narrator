"""OpenAI-compatible online speech, with private optional credentials."""
import http.client
import ipaddress
import json
import os
import socket
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path


WILDCARDS = {ipaddress.ip_address('0.0.0.0'), ipaddress.ip_address('::')}


def _unmapped(address):
    return getattr(address, 'ipv4_mapped', None) or address


def loopback_addresses(host):
    """The loopback IPs a host name stands for; [] when it is not a loopback host."""
    host = (host or '').lower()
    if host.rstrip('.') == 'localhost':
        return [ipaddress.ip_address('127.0.0.1'), ipaddress.ip_address('::1')]
    try:
        address = _unmapped(ipaddress.ip_address(host))
    except ValueError:
        return []
    return [address] if address.is_loopback else []


def endpoint_url(endpoint):
    url = urllib.parse.urlsplit(str(endpoint).strip().rstrip('/'))
    if not url.hostname or url.username or url.password or url.query or url.fragment:
        raise ValueError('Enter a provider base URL without credentials, query or fragment')
    try:
        port = url.port
    except ValueError:
        port = -1
    if port is not None and not 1 <= port <= 65535:
        raise ValueError('Enter a port between 1 and 65535')
    if url.scheme != 'https' and not (url.scheme == 'http' and loopback_addresses(url.hostname)):
        raise ValueError('Use HTTPS for remote providers')
    return urllib.parse.urlunsplit(url)


def endpoint_port(url):
    return url.port if url.port is not None else (443 if url.scheme == 'https' else 80)


def _proc_address(text):
    """Address column of /proc/net/tcp{,6}: 32-bit words in host byte order."""
    address, port = text.split(':')
    raw = bytes.fromhex(address)
    raw = b''.join(raw[i:i + 4][::-1] if sys.byteorder == 'little' else raw[i:i + 4] for i in range(0, len(raw), 4))
    return _unmapped(ipaddress.ip_address(raw)), int(port, 16)


def _socket_rows(proc_net):
    """(local, remote, state, uid) of every TCP socket in the kernel's tables."""
    for name in ('tcp', 'tcp6'):
        try:
            lines = (Path(proc_net) / name).read_text().splitlines()[1:]
        except OSError:
            continue
        for line in lines:
            fields = line.split()
            try:
                yield _proc_address(fields[1]), _proc_address(fields[2]), fields[3], int(fields[7])
            except (IndexError, ValueError):
                continue


def loopback_owned_by_user(host, port, proc_net='/proc/net', uid=None):
    """True when every socket listening for host:port belongs to this user, and there is one.

    For readiness messages only (reader.translator_reachable): nothing is sent on this
    answer. The guard before anything is sent is require_own_peer() on the connected socket
    itself, because the listener can change between this look-up and a connection. The
    kernel's socket table records the owner uid of each socket; wildcard listeners
    (0.0.0.0, ::) count too."""
    uid = os.getuid() if uid is None else uid
    wanted = set(loopback_addresses(host))
    if not wanted:
        return False
    # :: (dual-stack) accepts IPv4 and IPv6 connections, 0.0.0.0 only IPv4 ones.
    wanted |= {w for w in WILDCARDS if w.version == 6 or any(a.version == 4 for a in wanted)}
    owners = {owner for local, _, state, owner in _socket_rows(proc_net)
              if state == '0A' and local[1] == port and local[0] in wanted}
    return owners == {uid}


def _socket_endpoint(address):
    return _unmapped(ipaddress.ip_address(str(address[0]).split('%', 1)[0])), int(address[1])


def peer_owners(sock, proc_net='/proc/net'):
    """UIDs of the socket at the other end of this CONNECTED loopback TCP socket: the rows of
    /proc/net/tcp{,6} whose local address is our peer and whose remote address is our own
    address and port. While our socket is open that 4-tuple names exactly the server socket
    the kernel connected us to (an accepted socket keeps its listener's owner, SYN_RECV rows
    print the listener's owner), so the answer is bound to this connection, not to whoever
    listens on the port before or after. LISTEN and TIME_WAIT rows (the latter print uid 0)
    never count; a socket connected to itself has no peer."""
    ours, theirs = _socket_endpoint(sock.getsockname()), _socket_endpoint(sock.getpeername())
    if not theirs[0].is_loopback or ours == theirs:
        return []
    return [owner for local, remote, state, owner in _socket_rows(proc_net)
            if state.upper() not in ('06', '0A') and local == theirs and remote == ours]


def not_sent(where):
    return ValueError(f'Nothing sent: no server of yours listens on {where}. '
                      'Start your local provider under your own user, or check the endpoint.')


def require_own_peer(sock, proc_net='/proc/net', uid=None):
    """Called on the connected socket before a single byte (token, page text, even the request
    line) is written to it: the other end must be a loopback socket of this user, and every
    socket found there must be this user's. Fails closed when the owner cannot be found (the
    server's row is listed with the handshake; a short grace)."""
    uid = os.getuid() if uid is None else uid
    owners = []
    for _ in range(5):
        owners = peer_owners(sock, proc_net)
        if owners:
            break
        time.sleep(0.01)
    if not owners or any(owner != uid for owner in owners):
        host, port = sock.getpeername()[:2]
        raise not_sent(f'{host}:{port}')


def connect_owned(address, timeout, source_address=None):
    """socket.create_connection for loopback providers: only to loopback IPs, and the
    connected socket is handed to HTTP only after require_own_peer() passed on it; a refused
    socket is closed unused."""
    host, port = address
    error = OSError(f'{host} is not a loopback address')
    for ip in loopback_addresses(host):
        try:
            sock = socket.create_connection((str(ip), port), timeout)
        except OSError as failure:
            error = failure
            continue
        try:
            require_own_peer(sock)
            sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        except BaseException:
            sock.close()
            raise
        return sock
    raise error


class OwnedHTTPConnection(http.client.HTTPConnection):
    """Connects (and checks the connected socket) before the request is even built:
    putrequest() opens the connection first, so no byte is queued for an unchecked socket."""

    def connect(self):
        self.sock = connect_owned((self.host, self.port), self.timeout, self.source_address)

    def putrequest(self, *args, **kwargs):
        if self.sock is None:
            self.connect()
        super().putrequest(*args, **kwargs)


class OwnedHTTPSConnection(http.client.HTTPSConnection):
    def connect(self):
        self.sock = connect_owned((self.host, self.port), self.timeout, self.source_address)
        try:
            self.sock = self._context.wrap_socket(self.sock, server_hostname=self.host)
        except BaseException:
            self.sock.close()
            self.sock = None
            raise

    def putrequest(self, *args, **kwargs):
        if self.sock is None:
            self.connect()
        super().putrequest(*args, **kwargs)


class OwnedHTTPHandler(urllib.request.HTTPHandler):
    def http_open(self, req):
        return self.do_open(OwnedHTTPConnection, req)


class OwnedHTTPSHandler(urllib.request.HTTPSHandler):
    def https_open(self, req):
        return self.do_open(OwnedHTTPSConnection, req, context=self._context)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def api_request(endpoint, path, token, payload=None, limit=32 * 1024 * 1024, timeout=60):
    base = endpoint_url(endpoint)
    if not base.endswith('/v1'):
        base += '/v1'
    headers = {'Content-Type': 'application/json'}
    if token:
        if '\n' in token or '\r' in token:
            raise ValueError('Invalid token')
        headers['Authorization'] = 'Bearer ' + token
    request = urllib.request.Request(base + path, headers=headers,
                                     data=json.dumps(payload).encode() if payload is not None else None)
    url = urllib.parse.urlsplit(base)
    handlers = [NoRedirect()]  # no redirects at all: the checked endpoint is the only one contacted
    if loopback_addresses(url.hostname):
        # Local providers: never through an environment proxy, only to loopback IPs, and only
        # over a connection whose other end was checked to be this user's (connect_owned:
        # connect, require_own_peer on that socket, then send). No listener look-up decides.
        handlers += [urllib.request.ProxyHandler({}), OwnedHTTPHandler(), OwnedHTTPSHandler()]
    try:
        with urllib.request.build_opener(*handlers).open(request, timeout=timeout) as response:
            data = response.read(limit + 1)
            if len(data) > limit:
                raise ValueError('Provider response is too large')
            return data
    except urllib.error.HTTPError as error:
        raise ValueError(f'Server returned HTTP {error.code}. Check endpoint, token and model.') from None
    except urllib.error.URLError:
        raise ValueError('Cannot reach the server. Check that it is running, the endpoint and the network.') from None
    except (http.client.HTTPException, OSError):
        raise ValueError('The server closed the connection or sent an invalid reply.') from None


def saved_token(path, endpoint):
    try:
        data = json.loads(Path(path).read_text())
        return str(data.get('token', '')) if data.get('endpoint') == endpoint_url(endpoint) else ''
    except (OSError, ValueError, TypeError):
        return ''


def store_token(path, endpoint, token, remember):
    path = Path(path)
    if not remember or not token:
        path.unlink(missing_ok=True)
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temp = tempfile.mkstemp(prefix='.speech-token-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as output:
            json.dump({'endpoint': endpoint_url(endpoint), 'token': token}, output)
        os.replace(temp, path)
    finally:
        Path(temp).unlink(missing_ok=True)


# A llama.cpp router (`llama-server --models-preset models.ini`) lists every models.ini section in
# /v1/models, also when no model file exists for it. Same rule as maprisma_core_kit's
# localServerModelLoadable (kit v0.4.3); nothing here downloads a model.
_MODEL_FLAGS = {'-m', '--model', '-hf', '-hfr', '--hf-repo', '-mu', '--model-url', '-dr', '--docker-repo'}
_ALIAS_FLAGS = {'-a', '--alias'}
_LIVE_STATES = {'loaded', 'loading', 'sleeping'}
_MISSING_STATES = {'incomplete', 'downloading', 'download_failed', 'failed'}


def _model_value(value):
    return isinstance(value, str) and bool(value.strip()) and not value.strip().startswith('-')


def _shortcut_flag(arg):
    """A built-in model shortcut (`--gpt-oss-20b-default`, `--fim-qwen-7b-spec`); not `--spec-default`."""
    if not arg.startswith('--') or arg == '--spec-default':
        return False
    stem = arg[2:]
    if stem.endswith('-default'):
        return len(stem) > len('-default')
    return stem.startswith('fim-') and stem.endswith('-spec')


def _names_model(args):
    i = 0
    while i < len(args):
        arg = args[i]
        if isinstance(arg, str):
            if arg in _ALIAS_FLAGS:
                i += 2  # its value is a name, never a flag
                continue
            if _shortcut_flag(arg):
                return True
            if arg in _MODEL_FLAGS:
                if i + 1 < len(args) and _model_value(args[i + 1]):
                    return True
            else:
                eq = arg.find('=')
                if eq > 0 and arg[:eq] in _MODEL_FLAGS and _model_value(arg[eq + 1:]):
                    return True
        i += 1
    return False


def local_server_model_loadable(row):
    """Whether a /v1/models row can be loaded: no `status` map → yes (single-model servers, LM
    Studio, Ollama); `status.value` loaded/loading/sleeping → yes, incomplete/downloading/
    download_failed/failed → no; else yes when `status.args` names a model or `source` is a
    non-empty string other than 'preset' (e.g. 'models_dir')."""
    status = row.get('status')
    if not isinstance(status, dict):
        return True
    value = status.get('value')
    if not isinstance(value, str):
        value = None  # an odd value (a list, a map) is no state, as in the kit
    if value in _LIVE_STATES:
        return True
    if value in _MISSING_STATES:
        return False
    args = status.get('args')
    if isinstance(args, list) and _names_model(args):
        return True
    source = row.get('source')
    return isinstance(source, str) and bool(source) and source != 'preset'


def list_models(endpoint, token):
    data = json.loads(api_request(endpoint, '/models', token, limit=2 * 1024 * 1024))
    if not isinstance(data, dict) or not isinstance(data.get('data', []), list):
        raise ValueError('Provider returned no model list')
    return sorted({item['id'] for item in data.get('data', [])
                   if isinstance(item, dict) and isinstance(item.get('id'), str) and len(item['id']) <= 256
                   and local_server_model_loadable(item)})[:200]


def synthesize(config, token, text, output):
    if not text.strip() or len(text) > 4096:
        raise ValueError('Speech input must contain 1–4096 characters')
    model, voice = config.get('online_model', '').strip(), config.get('online_voice', '').strip()
    if not model or not voice:
        raise ValueError('Choose an online speech model and voice')
    data = api_request(config['online_endpoint'], '/audio/speech', token,
                       {'model': model, 'voice': voice, 'input': text, 'response_format': 'wav', 'speed': 1.0})
    if len(data) < 44 or data[:4] != b'RIFF' or data[8:12] != b'WAVE':
        raise ValueError('Provider did not return WAV audio. Use a compatible speech endpoint.')
    Path(output).write_bytes(data)
    os.chmod(output, 0o600)


if __name__ == '__main__':
    try:
        payload = json.loads(sys.stdin.readline())
        config, token = payload['settings'], payload.get('token', '')
        if payload.get('action') == 'models':
            print(json.dumps({'models': list_models(config['online_endpoint'], token)}))
        else:
            synthesize(config, token, Path(payload['input']).read_text(), payload['output'])
    except (ValueError, KeyError, OSError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
