#!/usr/bin/env python3
"""HTTP forward proxy for the phone: listens on 192.168.42.2:3128 and forwards to
the proxy the host itself uses.

The phone only has usb0 (192.168.42.1/24) and the host is 192.168.42.2; there is
no routing or NAT between them, so the phone cannot reach the internet on its own.
Installing Plasma, its Mesa build dependencies and the Mesa sources all need
network access.

This proxy does exactly one thing: it hands a request from the phone to the proxy
the host is already using (127.0.0.1:20171 in the development setup) and streams
the response back.

    pacman (phone) --XferCommand curl --proxy 192.168.42.2:3128--> this proxy
                  --CONNECT / absolute URI--> 127.0.0.1:20171 --> internet

Both request shapes are supported:
  * plain proxy requests (GET http://host/path), used by pacman for http mirrors
  * CONNECT host:443, used for https (the Mesa sources)

Usage:
    python3 serve-proxy.py [--bind 0.0.0.0] [--port 3128] [--upstream HOST:PORT]
"""

import argparse
import http.client
import select
import socket
import socketserver
import sys
from http.server import BaseHTTPRequestHandler

UPSTREAM = ('127.0.0.1', 20171)
HOP = {'connection', 'proxy-connection', 'keep-alive', 'proxy-authenticate',
       'proxy-authorization', 'te', 'trailers', 'transfer-encoding', 'upgrade'}
CHUNK = 64 * 1024


def log(msg):
    print(msg, file=sys.stderr, flush=True)


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    server_version = 'm2582-proxy'

    def log_message(self, fmt, *a):  # one line per request is too noisy
        pass

    # ---- plain proxy requests -------------------------------------------
    def _forward(self):
        if not self.path.startswith('http://'):
            self.send_error(400, 'only absolute-URI http:// requests here')
            return
        fwd = {}
        for k, v in self.headers.items():
            if k.lower() in HOP:
                continue
            fwd[k] = v
        conn = http.client.HTTPConnection(*UPSTREAM, timeout=180)
        try:
            conn.request(self.command, self.path, headers=fwd)
            r = conn.getresponse()
        except Exception as e:  # unreachable upstream becomes a 502 on the phone
            log(f'!! upstream: {e}  {self.command} {self.path}')
            self.send_error(502, f'upstream {UPSTREAM} failed: {e}')
            return
        body_len = 0
        self.send_response(r.status, r.reason)
        for k, v in r.getheaders():
            if k.lower() in HOP:
                continue
            self.send_header(k, v)
        self.end_headers()
        try:
            while True:
                data = r.read(CHUNK)
                if not data:
                    break
                self.wfile.write(data)
                body_len += len(data)
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            conn.close()
        log(f'   {self.command} {self.path} -> {r.status} {body_len} B')

    do_GET = _forward
    do_HEAD = _forward
    do_POST = _forward

    # ---- CONNECT tunnel (https) -----------------------------------------
    def do_CONNECT(self):
        try:
            up = socket.create_connection(UPSTREAM, timeout=30)
        except OSError as e:
            self.send_error(502, f'upstream {UPSTREAM} failed: {e}')
            return
        req = (f'CONNECT {self.path} HTTP/1.1\r\n'
               f'Host: {self.path}\r\n\r\n').encode()
        up.sendall(req)
        # After upstream's 200 the connection is a raw byte stream, so only the
        # response head is parsed here.
        head = b''
        up.settimeout(30)
        try:
            while b'\r\n\r\n' not in head:
                b = up.recv(1024)
                if not b:
                    break
                head += b
        except OSError:
            pass
        first = head.split(b'\r\n', 1)[0]
        log(f'   CONNECT {self.path} -> {first.decode(errors="replace")}')
        if b' 200' not in first:
            self.send_error(502, f'upstream refused CONNECT: {first!r}')
            up.close()
            return
        self.send_response(200, 'Connection established')
        self.end_headers()
        up.setblocking(False)
        self.connection.setblocking(False)
        socks = [self.connection, up]
        try:
            while True:
                r, _, x = select.select(socks, [], socks, 300)
                if x or not r:
                    break
                for s in r:
                    data = s.recv(CHUNK)
                    if not data:
                        return
                    (up if s is self.connection else self.connection).sendall(data)
        except OSError:
            pass
        finally:
            up.close()


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True


def main():
    global UPSTREAM
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--bind', default='0.0.0.0',
                    help='listen address (default 0.0.0.0, so it also works before usb0 has an address)')
    ap.add_argument('--port', type=int, default=3128)
    ap.add_argument('--upstream', default='127.0.0.1:20171',
                    help='host:port of the proxy to forward to')
    a = ap.parse_args()
    host, _, port = a.upstream.rpartition(':')
    if host:
        UPSTREAM = (host, int(port))
    log(f'm2582 proxy: {a.bind}:{a.port} -> {UPSTREAM[0]}:{UPSTREAM[1]}')
    Server((a.bind, a.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
