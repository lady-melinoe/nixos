#!/usr/bin/env python3
import argparse
import datetime
import ipaddress
import json
import os
import re
import smtplib
import ssl
import subprocess
import threading
import time
import traceback
from email.message import EmailMessage
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import argon2
import josepy
from acme import challenges, client, crypto_util, errors, messages
from cryptography import x509
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec, rsa

TXT_PATTERN = re.compile(r"[A-Za-z0-9_-]{43}")
TXT_TTL = 1
TXT_KEPT = 10  # apex, wildcard and several clients can validate one name at once
MAX_BODY = 4096  # bytes
VERIFY_SLOTS = 4  # concurrent argon2 verifications, bounding their memory
PROXY_SIGNATURE = b"\r\n\r\n\x00\r\nQUIT\n"
PROXY_HEADER = 16  # signature, version/command, family, payload length
PROXY_LOCAL = 0x20
PROXY_PROXY = 0x21
PROXY_ADDRESS_LENGTH = {0x11: 4, 0x21: 16}  # TCP over IPv4, TCP over IPv6
LETS_ENCRYPT = "https://acme-v02.api.letsencrypt.org/directory"
RENEW_CHECK = 3 * 60 * 60  # seconds
SOA_TIMERS = "3600 600 604800 1"  # refresh retry expire negative-ttl
APEX_TTL = 60
SEED_RETRY = 5  # seconds
RETRY_FIRST = 15 * 60  # seconds, doubles per failure; LE allows 5 failed validations an hour
RETRY_MAX = 6 * 60 * 60  # seconds
WEEK = 7 * 24 * 60 * 60  # seconds
WEEKLY_CERTIFICATES = 4  # LE allows 5 per week for the same names
ALERT_AFTER = 3  # consecutive failures
ALERT_INTERVAL = 24 * 60 * 60  # seconds
SMTPS_PORT = 465
ORDER_DEADLINE = datetime.timedelta(minutes=3)


def parse_address(value):
    address = ipaddress.ip_address(value)
    return getattr(address, "ipv4_mapped", None) or address


def in_networks(address, networks):
    return any(address in network for network in networks)


def read_exact(sock, length):
    data = bytearray()
    while len(data) < length:
        chunk = sock.recv(length - len(data))
        if not chunk:
            raise ValueError("connection closed inside PROXY header")
        data += chunk
    return bytes(data)


def read_proxy_header(sock):
    header = read_exact(sock, PROXY_HEADER)
    if not header.startswith(PROXY_SIGNATURE):
        raise ValueError("missing PROXY v2 signature")
    command, family = header[12], header[13]
    payload = read_exact(sock, int.from_bytes(header[14:], "big"))
    if command == PROXY_LOCAL:
        return None
    if command != PROXY_PROXY:
        raise ValueError("unsupported PROXY version or command")
    size = PROXY_ADDRESS_LENGTH.get(family)
    if size is None or len(payload) < 2 * size:
        raise ValueError("unsupported PROXY address family")
    return parse_address(payload[:size])


class Zone:
    def __init__(self, zone, knotc):
        self.zone = zone.rstrip(".") + "."
        self.knotc = knotc
        self.lock = threading.Lock()
        self.history = {}

    def run(self, *args):
        return subprocess.run(
            [*self.knotc, *args], check=True, capture_output=True, text=True, timeout=10
        ).stdout

    def read(self, owner, rtype="TXT"):
        try:
            out = self.run("zone-read", self.zone, owner, rtype)
        except subprocess.CalledProcessError:
            return []
        return re.findall(rf'\s{rtype}\s+"?([^"\n]*)"?', out)

    def update(self, subdomain, value):
        owner = f"{subdomain}.{self.zone}"
        with self.lock:
            current = self.history.get(subdomain)
            if current is None:
                current = self.read(owner)
            values = [v for v in current if v != value][-(TXT_KEPT - 1):] + [value]

            self.run("zone-begin", self.zone)
            try:
                if self.read_pending(owner):
                    self.run("zone-unset", self.zone, owner, "TXT")
                for v in values:
                    self.run("zone-set", self.zone, owner, str(TXT_TTL), "TXT", f'"{v}"')
                self.run("-b", "zone-commit", self.zone)
            except Exception:
                self.run("zone-abort", self.zone)
                raise
            self.history[subdomain] = values

    def seed(self, nameservers, addresses, hostmaster):
        fqdns = [f"{ns.rstrip('.')}." for ns in nameservers]
        soa = f"{fqdns[0]} {hostmaster.rstrip('.')}. 1 {SOA_TIMERS}"
        with self.lock:
            missing_soa = not self.read(self.zone, "SOA")
            self.run("zone-begin", self.zone)
            try:
                if missing_soa:
                    self.run("zone-set", self.zone, self.zone, str(APEX_TTL), "SOA", soa)
                for rtype, values in (("NS", fqdns), ("A", addresses)):
                    if self.read_pending(self.zone, rtype):
                        self.run("zone-unset", self.zone, self.zone, rtype)
                    for value in values:
                        self.run("zone-set", self.zone, self.zone, str(APEX_TTL), rtype, value)
                self.run("-b", "zone-commit", self.zone)
            except Exception:
                self.run("zone-abort", self.zone)
                raise

    def read_pending(self, owner, rtype="TXT"):
        try:
            return bool(self.run("zone-get", self.zone, owner, rtype).strip())
        except subprocess.CalledProcessError:
            return False


def write_private(path, data):
    temporary = path.with_suffix(".tmp")
    with os.fdopen(os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "wb") as f:
        f.write(data)
    temporary.replace(path)


def private_pem(key):
    return key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    )


class Mailer:
    def __init__(self, recipient, sender, host, port, credentials):
        self.recipient = recipient
        self.sender = sender
        self.host = host
        self.port = port
        self.credentials = credentials

    def send(self, subject, body):
        user = password = None
        if self.credentials:
            user, password = Path(self.credentials).read_text().strip().split(":", 1)

        message = EmailMessage()
        message["From"] = self.sender or (user if user and "@" in user else self.recipient)
        message["To"] = self.recipient
        message["Subject"] = subject
        message.set_content(body)

        implicit = self.port == SMTPS_PORT
        connection = smtplib.SMTP_SSL if implicit else smtplib.SMTP
        options = {"context": ssl.create_default_context()} if implicit else {}
        with connection(self.host, self.port, timeout=30, **options) as smtp:
            smtp.ehlo()
            if not implicit and smtp.has_extn("starttls"):
                smtp.starttls(context=ssl.create_default_context())
            if user:
                smtp.login(user, password)
            smtp.send_message(message)


class Certificate:
    def __init__(self, zone, domain, state_dir, directory, contact, propagation_delay, profile, mailer):
        challenge = f"_acme-challenge.{domain.rstrip('.')}."
        if not challenge.endswith(f".{zone.zone}"):
            raise ValueError(f"{challenge} is not inside {zone.zone}")
        self.challenge = challenge[: -len(zone.zone) - 1]
        self.zone = zone
        self.domain = domain.rstrip(".")
        self.pem = Path(state_dir) / "tls.pem"
        self.account = Path(state_dir) / "account.key"
        self.directory = directory
        self.contact = contact
        self.propagation_delay = propagation_delay
        self.profile = profile
        self.mailer = mailer
        self.state_file = Path(state_dir) / "state.json"
        self.alerted_at = 0

    def account_key(self):
        if not self.account.exists():
            write_private(self.account, private_pem(rsa.generate_private_key(65537, 2048)))
        key = serialization.load_pem_private_key(self.account.read_bytes(), None)
        return josepy.JWKRSA(key=key)

    def connect(self):
        net = client.ClientNetwork(self.account_key(), user_agent="melinoe-acme-dns")
        acme = client.ClientV2(client.ClientV2.get_directory(self.directory, net), net)
        registration = messages.NewRegistration.from_data(
            email=self.contact, terms_of_service_agreed=True
        )
        try:
            acme.new_account(registration)
        except errors.ConflictError as e:
            net.account = messages.RegistrationResource(uri=e.location, body=messages.Registration())
        return acme

    def issue(self):
        acme = self.connect()
        key = private_pem(ec.generate_private_key(ec.SECP256R1()))
        order = acme.new_order(crypto_util.make_csr(key, [self.domain]), profile=self.profile or None)

        for authorization in order.authorizations:
            if authorization.body.status == messages.STATUS_VALID:
                continue
            challenge = next(
                c for c in authorization.body.challenges if isinstance(c.chall, challenges.DNS01)
            )
            response, validation = challenge.chall.response_and_validation(acme.net.key)
            self.zone.update(self.challenge, validation)
            time.sleep(self.propagation_delay)
            acme.answer_challenge(challenge, response)

        order = acme.poll_and_finalize(order, datetime.datetime.now() + ORDER_DEADLINE)
        state = self.load_state()
        state["issued"].append(time.time())
        self.save_state(state)
        write_private(self.pem, order.fullchain_pem.encode() + key)

    def due(self):
        if not self.pem.exists():
            return True
        certificate = x509.load_pem_x509_certificate(self.pem.read_bytes())
        names = certificate.extensions.get_extension_for_class(x509.SubjectAlternativeName)
        if self.domain not in names.value.get_values_for_type(x509.DNSName):
            return True
        expires = certificate.not_valid_after_utc
        margin = (expires - certificate.not_valid_before_utc) / 2
        return datetime.datetime.now(datetime.timezone.utc) > expires - margin

    def context(self):
        if not self.pem.exists():
            return None
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(self.pem)
        return context

    def load_state(self):
        fresh = {"directory": self.directory, "failures": 0, "retry_at": 0, "issued": [], "alerted_at": 0}
        if not self.state_file.exists():
            return fresh
        state = json.loads(self.state_file.read_text())
        return state if state["directory"] == self.directory else fresh

    def save_state(self, state):
        write_private(self.state_file, json.dumps(state).encode())

    def alert(self, problem):
        print(problem, flush=True)
        if not self.mailer or time.time() - self.alerted_at < ALERT_INTERVAL:
            return
        try:
            state = self.load_state()
            if time.time() - state["alerted_at"] < ALERT_INTERVAL:
                return
        except (OSError, ValueError, KeyError):
            state = None
        try:
            self.mailer.send(f"acme-dns: certificate renewal for {self.domain} is failing", problem)
            self.alerted_at = time.time()
            if state:
                state["alerted_at"] = self.alerted_at
                self.save_state(state)
        except Exception:
            traceback.print_exc()

    def step(self, server):
        if not self.due():
            return RENEW_CHECK

        state = self.load_state()
        now = time.time()
        if now < state["retry_at"]:
            return min(RENEW_CHECK, state["retry_at"] - now)

        state["issued"] = [t for t in state["issued"] if now - t < WEEK]
        if len(state["issued"]) >= WEEKLY_CERTIFICATES:
            self.alert(f"{len(state['issued'])} certificates issued this week and another is due, not ordering")
            return RENEW_CHECK

        state["failures"] += 1
        delay = min(RETRY_MAX, RETRY_FIRST * 2 ** min(state["failures"] - 1, 10))
        state["retry_at"] = now + delay
        self.save_state(state)

        try:
            self.issue()
        except Exception:
            traceback.print_exc()
            if state["failures"] >= ALERT_AFTER:
                self.alert(f"{state['failures']} failures in a row\n\n{traceback.format_exc()}")
            return min(RENEW_CHECK, delay)

        state = self.load_state()
        state.update(failures=0, retry_at=0, alerted_at=0)
        self.alerted_at = 0
        self.save_state(state)
        server.tls = self.context()
        print(f"issued certificate for {self.domain}", flush=True)
        return RENEW_CHECK

    def maintain(self, server):
        while True:
            try:
                delay = self.step(server)
            except Exception:
                self.alert(traceback.format_exc())
                delay = RETRY_FIRST
            time.sleep(delay)


class Handler(BaseHTTPRequestHandler):
    timeout = 10
    hasher = argon2.PasswordHasher()
    verifying = threading.BoundedSemaphore(VERIFY_SLOTS)

    def setup(self):
        self.request.settimeout(self.timeout)
        self.client = parse_address(self.client_address[0])
        self.rejected = None
        if in_networks(self.client, self.server.proxies):
            try:
                self.client = read_proxy_header(self.request) or self.client
            except (ValueError, OSError) as e:
                self.rejected = e
        if self.server.use_tls and not self.rejected:
            self.start_tls()
        super().setup()

    def start_tls(self):
        context = self.server.tls
        if context is None:
            self.rejected = "no certificate yet"
            return
        try:
            self.request = context.wrap_socket(
                self.request, server_side=True, do_handshake_on_connect=False
            )
            self.request.do_handshake()
        except OSError as e:
            self.rejected = e

    def finish(self):
        super().finish()
        if self.server.use_tls:
            self.request.close()

    def handle(self):
        if self.rejected:
            self.log_error("dropped connection: %s", self.rejected)
            return
        super().handle()

    def address_string(self):
        return str(self.client)

    def reply(self, status, body=None):
        data = b"" if body is None else json.dumps(body).encode()
        self.send_response(status)
        if data:
            self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def authenticate(self):
        account = self.server.accounts.get(self.headers.get("X-Api-User", ""))
        key = self.headers.get("X-Api-Key", "")
        if not account:
            return None
        try:
            with self.verifying:
                self.hasher.verify(account["password_hash"], key)
        except argon2.exceptions.VerificationError:
            return None
        if account["allowfrom"] and not in_networks(self.client, account["allowfrom"]):
            self.log_error("source not allowed for %s", account["subdomain"])
            return None
        return account

    def do_GET(self):
        self.reply(200 if self.path == "/health" else 404)

    def do_POST(self):
        try:
            length = int(self.headers.get("Content-Length", ""))
        except ValueError:
            length = 0
        raw = self.rfile.read(length) if 0 < length <= MAX_BODY else b""

        if self.path != "/update":
            return self.reply(404)

        account = self.authenticate()
        if not account:
            return self.reply(401, {"error": "forbidden"})

        try:
            body = json.loads(raw)
            subdomain, txt = body["subdomain"], body["txt"]
        except (ValueError, KeyError, TypeError):
            return self.reply(400, {"error": "malformed_json_payload"})

        if subdomain != account["subdomain"]:
            return self.reply(401, {"error": "forbidden"})
        if not isinstance(txt, str) or not TXT_PATTERN.fullmatch(txt):
            return self.reply(400, {"error": "bad_txt"})

        try:
            self.server.zone.update(subdomain, txt)
        except (subprocess.SubprocessError, OSError) as e:
            self.log_error("update of %s failed: %s", subdomain, getattr(e, "stderr", None) or e)
            return self.reply(500, {"error": "db_error"})

        self.reply(200, {"txt": txt})


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--zone", required=True)
    parser.add_argument("--accounts", required=True)
    parser.add_argument("--listen", default="127.0.0.1:8053")
    parser.add_argument("--knotc", default="knotc")
    parser.add_argument("--knot-socket", default="/run/knot/knot.sock")
    parser.add_argument("--proxy-protocol", action="append", default=[], type=ipaddress.ip_network)
    parser.add_argument("--ns", action="append", default=[])
    parser.add_argument("--address", action="append", default=[])
    parser.add_argument("--hostmaster")
    parser.add_argument("--tls-domain")
    parser.add_argument("--state-dir", default="/var/lib/acme-dns")
    parser.add_argument("--acme-directory", default=LETS_ENCRYPT)
    parser.add_argument("--contact")
    parser.add_argument("--propagation-delay", type=float, default=10)  # seconds for replicas
    parser.add_argument("--profile", default="shortlived")
    parser.add_argument("--alert-to")
    parser.add_argument("--alert-from")
    parser.add_argument("--smtp-host", default="localhost")
    parser.add_argument("--smtp-port", type=int, default=SMTPS_PORT)
    parser.add_argument("--smtp-credentials")
    parser.add_argument("--test-alert", action="store_true")
    args = parser.parse_args()

    mailer = None
    if args.alert_to:
        mailer = Mailer(
            args.alert_to,
            args.alert_from,
            args.smtp_host,
            args.smtp_port,
            args.smtp_credentials,
        )
    if args.test_alert:
        if not mailer:
            parser.error("--test-alert needs --alert-to")
        mailer.send("acme-dns: test alert", "Alerts from acme-dns reach you.")
        return

    with open(args.accounts) as f:
        accounts = json.load(f)
    for account in accounts.values():
        argon2.extract_parameters(account["password_hash"])
        account["allowfrom"] = [ipaddress.ip_network(n) for n in account.get("allowfrom", [])]

    host, port = args.listen.rsplit(":", 1)
    server = ThreadingHTTPServer((host, int(port)), Handler)
    server.accounts = accounts
    server.proxies = args.proxy_protocol
    server.zone = Zone(args.zone, [args.knotc, "-s", args.knot_socket])
    while args.ns:
        try:
            server.zone.seed(args.ns, args.address, args.hostmaster or f"hostmaster.{args.zone}")
            break
        except (subprocess.SubprocessError, OSError) as e:
            print(f"cannot seed {args.zone}: {getattr(e, 'stderr', None) or e}", flush=True)
            time.sleep(SEED_RETRY)
    server.use_tls = bool(args.tls_domain)
    if server.use_tls:
        certificate = Certificate(
            server.zone,
            args.tls_domain,
            args.state_dir,
            args.acme_directory,
            args.contact,
            args.propagation_delay,
            args.profile,
            mailer,
        )
        server.tls = certificate.context()
        threading.Thread(target=certificate.maintain, args=(server,), daemon=True).start()
    server.serve_forever()


if __name__ == "__main__":
    main()
