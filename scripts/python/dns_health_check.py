#!/usr/bin/env python3
"""
dns_health_check.py — DNS Resolution Health Monitor
====================================================
Validates DNS resolution for a list of hostnames across multiple resolvers.
Detects mismatches, timeouts, and NXDOMAIN conditions.
Useful for validating DNS propagation after config changes.

Usage:
    python3 dns_health_check.py --hosts hosts.txt
    python3 dns_health_check.py --host api.example.com --expected-ip 10.0.0.5
    python3 dns_health_check.py --hosts hosts.txt --resolvers 8.8.8.8,1.1.1.1
"""

import argparse
import json
import socket
import sys
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass, asdict
from datetime import datetime
from typing import Optional

# Optional: use dnspython for richer queries if available
try:
    import dns.resolver
    import dns.exception
    HAS_DNSPYTHON = True
except ImportError:
    HAS_DNSPYTHON = False


@dataclass
class DNSResult:
    hostname: str
    resolved_ips: list
    resolver_used: str
    record_type: str
    status: str           # OK | FAIL | MISMATCH | TIMEOUT | NXDOMAIN
    latency_ms: float
    expected_ip: Optional[str]
    error: Optional[str]


def resolve_with_socket(hostname: str) -> tuple[list, float]:
    """Resolve hostname using system resolver (stdlib)."""
    import time
    start = time.monotonic()
    try:
        results = socket.getaddrinfo(hostname, None)
        ips = list({r[4][0] for r in results})
        elapsed = (time.monotonic() - start) * 1000
        return ips, elapsed
    except socket.gaierror as e:
        raise


def resolve_with_dnspython(hostname: str, resolver_ip: str, record_type: str = "A") -> tuple[list, float]:
    """Resolve using a specific DNS resolver via dnspython."""
    import time
    resolver = dns.resolver.Resolver()
    resolver.nameservers = [resolver_ip]
    resolver.timeout = 5
    resolver.lifetime = 10
    start = time.monotonic()
    answers = resolver.resolve(hostname, record_type)
    elapsed = (time.monotonic() - start) * 1000
    ips = [str(rdata) for rdata in answers]
    return ips, elapsed


def check_dns(
    hostname: str,
    resolver_ip: str = "system",
    record_type: str = "A",
    expected_ip: Optional[str] = None,
) -> DNSResult:
    """Perform DNS resolution and return a structured result."""
    try:
        if HAS_DNSPYTHON and resolver_ip != "system":
            ips, latency = resolve_with_dnspython(hostname, resolver_ip, record_type)
        else:
            ips, latency = resolve_with_socket(hostname)

        status = "OK"
        if expected_ip and expected_ip not in ips:
            status = "MISMATCH"

        return DNSResult(
            hostname=hostname,
            resolved_ips=ips,
            resolver_used=resolver_ip,
            record_type=record_type,
            status=status,
            latency_ms=round(latency, 2),
            expected_ip=expected_ip,
            error=None,
        )

    except socket.gaierror as e:
        err_msg = str(e)
        status = "NXDOMAIN" if "Name or service not known" in err_msg else "FAIL"
        return DNSResult(
            hostname=hostname, resolved_ips=[], resolver_used=resolver_ip,
            record_type=record_type, status=status, latency_ms=0.0,
            expected_ip=expected_ip, error=err_msg,
        )
    except Exception as e:
        error_name = type(e).__name__
        status = "TIMEOUT" if "timeout" in error_name.lower() else "FAIL"
        return DNSResult(
            hostname=hostname, resolved_ips=[], resolver_used=resolver_ip,
            record_type=record_type, status=status, latency_ms=0.0,
            expected_ip=expected_ip, error=str(e),
        )


def print_table(results: list[DNSResult]) -> None:
    """Print color-coded DNS check results."""
    RESET = "\033[0m"; RED = "\033[0;31m"; GREEN = "\033[0;32m"
    YELLOW = "\033[1;33m"; CYAN = "\033[0;36m"
    status_colors = {"OK": GREEN, "FAIL": RED, "MISMATCH": YELLOW,
                     "TIMEOUT": RED, "NXDOMAIN": RED}

    print(f"\n{CYAN}{'━' * 90}{RESET}")
    print(f"{CYAN}  DNS Health Check Report — {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}{RESET}")
    print(f"{CYAN}{'━' * 90}{RESET}\n")
    print(f"{'HOSTNAME':<40} {'STATUS':<12} {'LATENCY(ms)':<14} {'RESOLVER':<16} RESOLVED IPs")
    print("-" * 110)

    for r in results:
        color = status_colors.get(r.status, RESET)
        ips_str = ", ".join(r.resolved_ips) if r.resolved_ips else (r.error or "N/A")
        print(f"{r.hostname:<40} {color}{r.status:<12}{RESET} {r.latency_ms:<14} {r.resolver_used:<16} {ips_str}")

    print()
    statuses = [r.status for r in results]
    print(
        f"Summary: {GREEN}{statuses.count('OK')} OK{RESET}  "
        f"{YELLOW}{statuses.count('MISMATCH')} MISMATCH{RESET}  "
        f"{RED}{statuses.count('FAIL') + statuses.count('NXDOMAIN') + statuses.count('TIMEOUT')} FAILED{RESET}\n"
    )


def main():
    parser = argparse.ArgumentParser(description="DNS Resolution Health Checker")
    parser.add_argument("--host",        help="Single hostname to check")
    parser.add_argument("--hosts",       help="File with one hostname per line")
    parser.add_argument("--expected-ip", help="Expected IP (mismatch if not in results)")
    parser.add_argument("--resolvers",   default="system",
                        help="Comma-separated resolver IPs (default: system). Requires dnspython for custom resolvers.")
    parser.add_argument("--record-type", default="A", choices=["A", "AAAA", "CNAME", "MX", "TXT"],
                        help="DNS record type (default: A)")
    parser.add_argument("--workers",     type=int, default=10)
    parser.add_argument("--json-output", action="store_true")
    args = parser.parse_args()

    hostnames: list[str] = []
    if args.host:
        hostnames.append(args.host)
    if args.hosts:
        with open(args.hosts) as f:
            for line in f:
                h = line.strip()
                if h and not h.startswith("#"):
                    hostnames.append(h)

    if not hostnames:
        parser.print_help(); sys.exit(1)

    resolvers = [r.strip() for r in args.resolvers.split(",")]
    if not HAS_DNSPYTHON and resolvers != ["system"]:
        print("⚠ dnspython not installed. Using system resolver only.")
        print("  Install with: pip3 install dnspython")
        resolvers = ["system"]

    # Cross-product: each hostname × each resolver
    tasks = [(h, r) for h in hostnames for r in resolvers]
    results: list[DNSResult] = []

    with ThreadPoolExecutor(max_workers=args.workers) as executor:
        futures = {
            executor.submit(check_dns, h, r, args.record_type, args.expected_ip): (h, r)
            for h, r in tasks
        }
        for future in as_completed(futures):
            results.append(future.result())

    if args.json_output:
        print(json.dumps([asdict(r) for r in results], indent=2))
    else:
        print_table(results)

    statuses = [r.status for r in results]
    if any(s in statuses for s in ["FAIL", "NXDOMAIN", "TIMEOUT"]):
        sys.exit(2)
    elif "MISMATCH" in statuses:
        sys.exit(1)
    sys.exit(0)


if __name__ == "__main__":
    main()
