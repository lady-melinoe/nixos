from __future__ import annotations

import argparse
import csv
import errno
import logging
import signal
import socket
import time
from dataclasses import dataclass
from socket import AF_INET

from pyroute2 import IPRoute
from pyroute2.netlink.exceptions import NetlinkError

log = logging.getLogger("haproxy-anycast")

RT_TABLE_MAIN = 254
IFF_UP = 0x1
SOCKET_TIMEOUT = 2.0


@dataclass(frozen=True)
class Service:
    interface: str
    address: str
    proxies: tuple[str, ...]


def parse_service(text: str) -> Service:
    interface, address, proxies = text.split("=")
    return Service(interface, address, tuple(proxies.split(",")))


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


def service_health(rows: list[dict[str, str]], service: Service) -> bool | None:
    states = [proxy_health(rows, proxy) for proxy in service.proxies]
    if False in states:
        return False
    if None in states:
        return None
    return True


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


def reconcile(ipr: IPRoute, path: str, services: list[Service]) -> None:
    try:
        rows = read_stats(path)
    except OSError as exc:
        log.debug("reading %s: %s", path, exc)
        rows = []
    for service in services:
        healthy = service_health(rows, service)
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
        description="Keep an anycast interface up for each service HAProxy has a healthy backend for."
    )
    parser.add_argument("--socket", required=True)
    parser.add_argument("--interval", type=float, default=1.0)
    parser.add_argument(
        "--service",
        type=parse_service,
        action="append",
        required=True,
        metavar="INTERFACE=ADDRESS=PROXY[,PROXY...]",
    )
    args = parser.parse_args()

    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    with IPRoute() as ipr:
        try:
            while True:
                reconcile(ipr, args.socket, args.service)
                time.sleep(args.interval)
        except SystemExit:
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
            for service in args.service:
                destroy(ipr, service)
            raise


if __name__ == "__main__":
    main()
