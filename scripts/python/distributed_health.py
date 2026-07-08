#!/usr/bin/env python3
"""
distributed_health.py — Health Checker for Distributed Systems
================================================================
Checks the health of Galera, Nginx, Elasticsearch, RabbitMQ, and Aerospike.
Designed to run as a cron job or on-call diagnostic tool.

Usage:
    python3 distributed_health.py --all
    python3 distributed_health.py --galera --nginx --elasticsearch
    python3 distributed_health.py --rabbitmq --aerospike
    python3 distributed_health.py --all --json-output
    python3 distributed_health.py --all --host 192.168.1.10
"""

import argparse
import json
import socket
import sys
import time
from dataclasses import dataclass, asdict
from datetime import datetime
from typing import Optional

try:
    import urllib.request
    import urllib.error
    HAS_URLLIB = True
except ImportError:
    HAS_URLLIB = False

try:
    import pymysql
    import pymysql.cursors
    HAS_PYMYSQL = True
except ImportError:
    HAS_PYMYSQL = False

try:
    import pika
    HAS_PIKA = True
except ImportError:
    HAS_PIKA = False


@dataclass
class HealthResult:
    service: str
    host: str
    port: int
    status: str          # OK | DEGRADED | CRITICAL | UNREACHABLE
    latency_ms: float
    details: dict
    error: Optional[str]
    checked_at: str


def fmt_ms(ms: float) -> str:
    return f"{ms:.1f}ms"


def tcp_ping(host: str, port: int, timeout: int = 5) -> tuple[bool, float]:
    """Test raw TCP connectivity to host:port. Returns (reachable, latency_ms)."""
    start = time.monotonic()
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True, (time.monotonic() - start) * 1000
    except (socket.timeout, ConnectionRefusedError, OSError):
        return False, 0.0


def http_get(url: str, timeout: int = 10) -> tuple[int, str, float]:
    """HTTP GET. Returns (status_code, body_snippet, latency_ms)."""
    start = time.monotonic()
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "SRE-HealthChecker/1.0"})
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = resp.read(2048).decode("utf-8", errors="replace")
            return resp.status, body, (time.monotonic() - start) * 1000
    except urllib.error.HTTPError as e:
        return e.code, str(e), (time.monotonic() - start) * 1000
    except Exception as e:
        return 0, str(e), (time.monotonic() - start) * 1000


# ─── Galera / MariaDB ────────────────────────────────────────────────────────
def check_galera(host: str, port: int = 3306, user: str = "sre_admin",
                 password: str = "") -> HealthResult:
    service = "Galera/MariaDB"
    if not HAS_PYMYSQL:
        return HealthResult(service=service, host=host, port=port, status="UNKNOWN",
                            latency_ms=0, details={"error": "pymysql not installed"},
                            error="pip3 install PyMySQL", checked_at=_now())

    reachable, tcp_ms = tcp_ping(host, port)
    if not reachable:
        return HealthResult(service=service, host=host, port=port, status="UNREACHABLE",
                            latency_ms=0, details={}, error="TCP connection failed", checked_at=_now())
    try:
        start = time.monotonic()
        conn = pymysql.connect(host=host, port=port, user=user, password=password,
                               charset="utf8mb4", cursorclass=pymysql.cursors.DictCursor,
                               connect_timeout=5)
        with conn.cursor() as cur:
            cur.execute("SHOW STATUS LIKE 'wsrep%'")
            wsrep = {r["Variable_name"]: r["Value"] for r in cur.fetchall()}
        conn.close()
        latency = (time.monotonic() - start) * 1000

        cluster_size = int(wsrep.get("wsrep_cluster_size", 0))
        cluster_status = wsrep.get("wsrep_cluster_status", "")
        local_state = wsrep.get("wsrep_local_state_comment", "")
        ready = wsrep.get("wsrep_ready", "OFF")
        flow_ctrl = float(wsrep.get("wsrep_flow_control_paused", 0))

        details = {
            "cluster_size": cluster_size,
            "cluster_status": cluster_status,
            "local_state": local_state,
            "ready": ready,
            "flow_control_paused": flow_ctrl,
        }

        if cluster_status != "Primary" or local_state != "Synced" or ready != "ON":
            status = "CRITICAL"
        elif cluster_size < 3:
            status = "DEGRADED"
        elif flow_ctrl > 0.1:
            status = "DEGRADED"
        else:
            status = "OK"

        return HealthResult(service=service, host=host, port=port, status=status,
                            latency_ms=round(latency, 2), details=details,
                            error=None, checked_at=_now())

    except Exception as e:
        return HealthResult(service=service, host=host, port=port, status="CRITICAL",
                            latency_ms=0, details={}, error=str(e), checked_at=_now())


# ─── Nginx ───────────────────────────────────────────────────────────────────
def check_nginx(host: str, port: int = 80) -> HealthResult:
    service = "Nginx"
    reachable, tcp_ms = tcp_ping(host, port)
    if not reachable:
        return HealthResult(service=service, host=host, port=port, status="UNREACHABLE",
                            latency_ms=0, details={}, error="TCP connection failed", checked_at=_now())

    code, body, latency = http_get(f"http://{host}:{port}/nginx-status")
    # Also try /health or root if /nginx-status isn't enabled
    if code == 404:
        code, body, latency = http_get(f"http://{host}:{port}/")

    details = {"http_status": code, "response_snippet": body[:200]}
    status = "OK" if code in (200, 301, 302) else "DEGRADED"
    if latency > 2000:
        status = "DEGRADED"

    return HealthResult(service=service, host=host, port=port, status=status,
                        latency_ms=round(latency, 2), details=details,
                        error=None if code > 0 else "HTTP request failed", checked_at=_now())


# ─── Elasticsearch ───────────────────────────────────────────────────────────
def check_elasticsearch(host: str, port: int = 9200) -> HealthResult:
    service = "Elasticsearch"
    reachable, _ = tcp_ping(host, port)
    if not reachable:
        return HealthResult(service=service, host=host, port=port, status="UNREACHABLE",
                            latency_ms=0, details={}, error="TCP connection failed", checked_at=_now())

    code, body, latency = http_get(f"http://{host}:{port}/_cluster/health")
    if code != 200:
        return HealthResult(service=service, host=host, port=port, status="CRITICAL",
                            latency_ms=round(latency, 2), details={"http_status": code},
                            error=f"HTTP {code}", checked_at=_now())

    try:
        health = json.loads(body)
        cluster_status = health.get("status", "red")
        details = {
            "cluster_name":      health.get("cluster_name"),
            "status":            cluster_status,
            "number_of_nodes":   health.get("number_of_nodes"),
            "active_shards":     health.get("active_shards"),
            "relocating_shards": health.get("relocating_shards"),
            "unassigned_shards": health.get("unassigned_shards"),
        }
        if cluster_status == "red":
            sre_status = "CRITICAL"
        elif cluster_status == "yellow":
            sre_status = "DEGRADED"
        else:
            sre_status = "OK"

        return HealthResult(service=service, host=host, port=port, status=sre_status,
                            latency_ms=round(latency, 2), details=details,
                            error=None, checked_at=_now())
    except json.JSONDecodeError as e:
        return HealthResult(service=service, host=host, port=port, status="DEGRADED",
                            latency_ms=round(latency, 2), details={},
                            error=f"JSON parse error: {e}", checked_at=_now())


# ─── RabbitMQ ────────────────────────────────────────────────────────────────
def check_rabbitmq(host: str, amqp_port: int = 5672,
                   mgmt_port: int = 15672,
                   user: str = "guest", password: str = "guest") -> HealthResult:
    service = "RabbitMQ"
    reachable, tcp_ms = tcp_ping(host, amqp_port)
    if not reachable:
        return HealthResult(service=service, host=host, port=amqp_port, status="UNREACHABLE",
                            latency_ms=0, details={}, error="AMQP port unreachable", checked_at=_now())

    # Try management API
    import base64
    credentials = base64.b64encode(f"{user}:{password}".encode()).decode()
    code, body, latency = http_get(f"http://{host}:{mgmt_port}/api/overview")

    if code == 200:
        try:
            data = json.loads(body)
            details = {
                "rabbitmq_version":  data.get("rabbitmq_version"),
                "erlang_version":    data.get("erlang_version"),
                "total_queues":      data.get("object_totals", {}).get("queues"),
                "total_connections": data.get("object_totals", {}).get("connections"),
                "total_consumers":   data.get("object_totals", {}).get("consumers"),
                "messages_ready":    data.get("queue_totals", {}).get("messages_ready"),
            }
            status = "OK"
        except Exception:
            details = {"http_status": code}
            status = "DEGRADED"
    else:
        # Management API unavailable — TCP is up so report degraded
        details = {"amqp_tcp": "UP", "management_api": f"HTTP {code}"}
        status = "DEGRADED"

    return HealthResult(service=service, host=host, port=amqp_port, status=status,
                        latency_ms=round(latency if code == 200 else tcp_ms, 2),
                        details=details, error=None, checked_at=_now())


# ─── Aerospike ───────────────────────────────────────────────────────────────
def check_aerospike(host: str, port: int = 3000) -> HealthResult:
    """Check Aerospike via raw TCP INFO command (no client library needed)."""
    service = "Aerospike"
    reachable, tcp_ms = tcp_ping(host, port)
    if not reachable:
        return HealthResult(service=service, host=host, port=port, status="UNREACHABLE",
                            latency_ms=0, details={}, error="TCP connection refused", checked_at=_now())

    try:
        start = time.monotonic()
        with socket.create_connection((host, port), timeout=5) as sock:
            # Aerospike native INFO protocol: send "statistics\n"
            sock.sendall(b"\x02\x01\x00\x00\x00\x00\x00\x0estatistics\n\n")
            raw = sock.recv(4096).decode("utf-8", errors="replace")
        latency = (time.monotonic() - start) * 1000

        # Parse key=value;key=value response
        details = {}
        if "=" in raw:
            for item in raw.split(";"):
                if "=" in item:
                    k, _, v = item.partition("=")
                    details[k.strip()] = v.strip()

        key_stats = {
            k: details.get(k)
            for k in ["cluster_size", "cluster_integrity", "uptime", "stat_read_success", "stat_write_success"]
        }

        cluster_integrity = details.get("cluster_integrity", "false")
        status = "OK" if cluster_integrity == "true" else "DEGRADED"

        return HealthResult(service=service, host=host, port=port, status=status,
                            latency_ms=round(latency, 2), details=key_stats,
                            error=None, checked_at=_now())
    except Exception as e:
        return HealthResult(service=service, host=host, port=port, status="CRITICAL",
                            latency_ms=0, details={}, error=str(e), checked_at=_now())


def _now() -> str:
    return datetime.now().strftime("%Y-%m-%d %H:%M:%S")


# ─── Pretty Print ────────────────────────────────────────────────────────────
def print_results(results: list[HealthResult]) -> None:
    RESET = "\033[0m"; RED = "\033[0;31m"; GREEN = "\033[0;32m"
    YELLOW = "\033[1;33m"; CYAN = "\033[0;36m"; BLUE = "\033[0;34m"
    status_colors = {
        "OK": GREEN, "DEGRADED": YELLOW,
        "CRITICAL": RED, "UNREACHABLE": RED, "UNKNOWN": BLUE,
    }
    print(f"\n{CYAN}{'━' * 70}{RESET}")
    print(f"{CYAN}  Distributed Systems Health Report — {_now()}{RESET}")
    print(f"{CYAN}{'━' * 70}{RESET}\n")

    for r in results:
        color = status_colors.get(r.status, RESET)
        icon = "✅" if r.status == "OK" else ("⚠️ " if r.status == "DEGRADED" else "❌")
        print(f"  {icon} {r.service:<22} {color}{r.status:<12}{RESET} {fmt_ms(r.latency_ms):<12} {r.host}:{r.port}")
        if r.details:
            for k, v in r.details.items():
                if v is not None:
                    print(f"      {k}: {v}")
        if r.error:
            print(f"      {RED}Error: {r.error}{RESET}")
        print()

    statuses = [r.status for r in results]
    print(f"{'━' * 70}")
    print(f"  {GREEN}{statuses.count('OK')} OK{RESET}  "
          f"{YELLOW}{statuses.count('DEGRADED')} DEGRADED{RESET}  "
          f"{RED}{statuses.count('CRITICAL') + statuses.count('UNREACHABLE')} CRITICAL/UNREACHABLE{RESET}\n")


def main():
    parser = argparse.ArgumentParser(description="Distributed Systems Health Checker")
    parser.add_argument("--host",          default="127.0.0.1", help="Default host for all checks")
    parser.add_argument("--all",           action="store_true",  help="Check all services")
    parser.add_argument("--galera",        action="store_true")
    parser.add_argument("--galera-host",   default=None)
    parser.add_argument("--galera-port",   type=int, default=3306)
    parser.add_argument("--galera-user",   default="sre_admin")
    parser.add_argument("--galera-pass",   default="")
    parser.add_argument("--nginx",         action="store_true")
    parser.add_argument("--nginx-host",    default=None)
    parser.add_argument("--nginx-port",    type=int, default=80)
    parser.add_argument("--elasticsearch", action="store_true")
    parser.add_argument("--es-host",       default=None)
    parser.add_argument("--es-port",       type=int, default=9200)
    parser.add_argument("--rabbitmq",      action="store_true")
    parser.add_argument("--rmq-host",      default=None)
    parser.add_argument("--rmq-port",      type=int, default=5672)
    parser.add_argument("--aerospike",     action="store_true")
    parser.add_argument("--aero-host",     default=None)
    parser.add_argument("--aero-port",     type=int, default=3000)
    parser.add_argument("--json-output",   action="store_true")
    args = parser.parse_args()

    results: list[HealthResult] = []
    default = args.host

    if args.all or args.galera:
        results.append(check_galera(args.galera_host or default, args.galera_port,
                                    args.galera_user, args.galera_pass))
    if args.all or args.nginx:
        results.append(check_nginx(args.nginx_host or default, args.nginx_port))
    if args.all or args.elasticsearch:
        results.append(check_elasticsearch(args.es_host or default, args.es_port))
    if args.all or args.rabbitmq:
        results.append(check_rabbitmq(args.rmq_host or default, args.rmq_port))
    if args.all or args.aerospike:
        results.append(check_aerospike(args.aero_host or default, args.aero_port))

    if not results:
        parser.print_help(); sys.exit(1)

    if args.json_output:
        print(json.dumps([asdict(r) for r in results], indent=2))
    else:
        print_results(results)

    statuses = [r.status for r in results]
    if "CRITICAL" in statuses or "UNREACHABLE" in statuses:
        sys.exit(2)
    elif "DEGRADED" in statuses:
        sys.exit(1)
    sys.exit(0)


if __name__ == "__main__":
    main()
