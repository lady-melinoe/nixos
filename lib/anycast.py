from __future__ import annotations

import argparse
import csv
import errno
import logging
import os
import re
import signal
import socket
import struct
import subprocess
import time
from dataclasses import dataclass
from socket import AF_INET

from pyroute2 import IPRoute
from pyroute2.netlink.exceptions import NetlinkError

log = logging.getLogger("anycast")

RT_TABLE_MAIN = 254
IFF_UP = 0x1
DNS_AA = 0x0400  # authoritative answer flag
DNS_RCODE = 0x000F  # response code bits
SOCKET_TIMEOUT = 2.0


@dataclass(frozen=True)
class Service:
    interface: str
    address: str
    checks: tuple[str, ...]


def parse_service(text: str) -> Service:
    interface, address, checks = text.split("=")
    return Service(interface, address, tuple(checks.split(",")))


def read_stats(path: str) -> list[dict[str, str]]:
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(SOCKET_TIMEOUT)
        sock.connect(path)
        sock.sendall(b"show stat\n")
        chunks = []
        while chunk := sock.recv(65536):
            chunks.append(chunk)
    text = b"".join(chunks).decode().removeprefix("# ")
    return list(csv.DictReader(text.splitlines()))


def proxy_health(rows: list[dict[str, str]], proxy: str) -> bool | None:
    pending = False
    for row in rows:
        if row["pxname"] != proxy or row["svname"] in ("FRONTEND", "BACKEND"):
            continue
        if not row["status"].startswith("UP"):
            continue
        if row["check_status"].removeprefix("* ") in ("", "INI"):
            pending = True
        else:
            return True
    return None if pending else False


def haproxy_health(rows: list[dict[str, str]], service: Service) -> bool | None:
    states = [proxy_health(rows, proxy) for proxy in service.checks]
    if False in states:
        return False
    if None in states:
        return None
    return True


def zone_served(server: str, zone: str) -> bool:
    labels = zone.rstrip(".").split(".")
    name = b"".join(bytes([len(label)]) + label.encode() for label in labels) + b"\0"
    ident = int.from_bytes(os.urandom(2))
    query = struct.pack("!6H", ident, 0, 1, 0, 0, 0) + name + struct.pack("!2H", 6, 1)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.settimeout(SOCKET_TIMEOUT)
        sock.connect((server, 53))
        sock.send(query)
        reply = sock.recv(4096)
    if len(reply) < 12:
        return False
    reply_ident, flags, _, answers = struct.unpack("!4H", reply[:8])
    authoritative = bool(flags & DNS_AA)
    return reply_ident == ident and authoritative and not flags & DNS_RCODE and answers > 0


def knot_zones(knotc: str, control: str) -> list[str] | None:
    try:
        status = subprocess.run(
            [knotc, "--socket", control, "zone-status", "+serial"],
            capture_output=True,
            text=True,
            timeout=SOCKET_TIMEOUT,
        )
    except subprocess.TimeoutExpired:
        return None
    return re.findall(r"^\[(.+?)\]", status.stdout, re.MULTILINE)


def dns_health(server: str, zones: list[str]) -> bool:
    for zone in zones:
        try:
            if zone_served(server, zone):
                return True
        except OSError as exc:
            log.debug("querying %s: %s", zone, exc)
    return False


def knot_source(
    server: str, knotc: str, control: str, services: list[Service]
) -> dict[Service, bool | None]:
    zones = knot_zones(knotc, control)
    if zones is None:
        return {service: None for service in services}
    return {
        service: dns_health(server, [z for z in zones if z not in service.checks])
        for service in services
    }


def haproxy_source(path: str, services: list[Service]) -> dict[Service, bool | None]:
    try:
        rows = read_stats(path)
    except OSError as exc:
        log.debug("reading %s: %s", path, exc)
        rows = []
    return {service: haproxy_health(rows, service) for service in services}


def find_link(ipr: IPRoute, name: str):
    for link in ipr.get_links():
        if link.get_attr("IFLA_IFNAME") == name:
            return link
    return None


def is_complete(ipr: IPRoute, link, service: Service) -> bool:
    index = link["index"]
    has_address = any(
        addr["index"] == index and addr.get_attr("IFA_LOCAL") == service.address
        for addr in ipr.get_addr(family=AF_INET)
    )
    has_route = any(
        route.get_attr("RTA_OIF") == index
        and route.get_attr("RTA_DST") == service.address
        and route["dst_len"] == 32
        for route in ipr.get_routes(family=AF_INET, table=RT_TABLE_MAIN)
    )
    return bool(link["flags"] & IFF_UP) and has_address and has_route


def create(ipr: IPRoute, service: Service) -> None:
    link = find_link(ipr, service.interface)
    if link is not None and is_complete(ipr, link, service):
        return
    if link is None:
        ipr.link("add", ifname=service.interface, kind="dummy")
        link = find_link(ipr, service.interface)
    index = link["index"]
    ipr.addr("replace", index=index, address=service.address, prefixlen=32)
    ipr.link("set", index=index, state="up")
    ipr.route(
        "replace",
        dst=f"{service.address}/32",
        oif=index,
        scope="link",
        table=RT_TABLE_MAIN,
    )
    log.info("%s up with %s", service.interface, service.address)


def destroy(ipr: IPRoute, service: Service) -> None:
    link = find_link(ipr, service.interface)
    if link is None:
        return
    try:
        ipr.link("del", index=link["index"])
    except NetlinkError as exc:
        if exc.code != errno.ENODEV:
            raise
    log.info("%s removed", service.interface)


def reconcile(ipr: IPRoute, health: dict[Service, bool | None]) -> None:
    for service, healthy in health.items():
        try:
            if healthy:
                create(ipr, service)
            elif healthy is False:
                destroy(ipr, service)
        except NetlinkError as exc:
            log.warning("%s: %s", service.interface, exc)


def stop(*_) -> None:
    raise SystemExit(0)


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Keep an anycast interface up for each healthy service."
    )
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--haproxy-socket")
    source.add_argument("--dns-server")
    parser.add_argument("--knotc")
    parser.add_argument("--knot-socket")
    parser.add_argument("--interval", type=float, default=1.0)
    parser.add_argument(
        "--service",
        type=parse_service,
        action="append",
        required=True,
        metavar="INTERFACE=ADDRESS=CHECK[,CHECK...]",
        help="CHECK is a proxy that must be up (HAProxy), or a zone to ignore (Knot).",
    )
    args = parser.parse_args()

    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    with IPRoute() as ipr:
        try:
            while True:
                if args.haproxy_socket:
                    health = haproxy_source(args.haproxy_socket, args.service)
                else:
                    health = knot_source(
                        args.dns_server, args.knotc, args.knot_socket, args.service
                    )
                reconcile(ipr, health)
                time.sleep(args.interval)
        except SystemExit:
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
            for service in args.service:
                destroy(ipr, service)
            raise


if __name__ == "__main__":
    main()
