#!/usr/bin/env python3
"""
tls_cert_checker.py — TLS Certificate Expiry Monitor
=====================================================
Checks SSL/TLS certificate expiry for a list of hosts.
Sends alerts when certificates are approaching expiry or already expired.

Usage:
    python3 tls_cert_checker.py --hosts hosts.txt --warn-days 30
    python3 tls_cert_checker.py --host api.example.com --port 443
    python3 tls_cert_checker.py --hosts hosts.txt --json-output

hosts.txt format:
    api.example.com
    api.example.com:8443
    internal-service.svc.cluster.local:443
"""

import argparse
import json
import socket
import ssl
import sys
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass, asdict
from datetime import datetime, timezone
from typing import Optional


@dataclass
class CertResult:
    host: str
    port: int
    status: str           # OK | WARN | CRITICAL | ERROR
    days_until_expiry: Optional[int]
    expiry_date: Optional[str]
    issuer: Optional[str]
    subject: Optional[str]
    error: Optional[str]


def get_cert_info(host: str, port: int = 443, timeout: int = 10) -> CertResult:
    """Retrieve TLS certificate metadata for a host:port."""
    try:
        ctx = ssl.create_default_context()
        with socket.create_connection((host, port), timeout=timeout) as sock:
            with ctx.wrap_socket(sock, server_hostname=host) as ssock:
                cert = ssock.getpeercert()

        # Parse expiry
        not_after_str = cert.get("notAfter", "")
        not_after = datetime.strptime(not_after_str, "%b %d %H:%M:%S %Y %Z").replace(
            tzinfo=timezone.utc
        )
        now = datetime.now(timezone.utc)
        days_left = (not_after - now).days

        # Parse issuer and subject
        def dn_to_str(dn_tuple):
            return ", ".join(f"{k}={v}" for rdn in dn_tuple for k, v in rdn)

        issuer = dn_to_str(cert.get("issuer", []))
        subject = dn_to_str(cert.get("subject", []))

        return CertResult(
            host=host,
            port=port,
            status="OK",  # Will be overridden below
            days_until_expiry=days_left,
            expiry_date=not_after.strftime("%Y-%m-%d %H:%M:%S UTC"),
            issuer=issuer,
            subject=subject,
            error=None,
        )
    except ssl.SSLCertVerificationError as e:
        return CertResult(host=host, port=port, status="ERROR",
                          days_until_expiry=None, expiry_date=None,
                          issuer=None, subject=None, error=f"SSL verification failed: {e}")
    except (socket.timeout, ConnectionRefusedError, OSError) as e:
        return CertResult(host=host, port=port, status="ERROR",
                          days_until_expiry=None, expiry_date=None,
                          issuer=None, subject=None, error=f"Connection failed: {e}")
    except Exception as e:
        return CertResult(host=host, port=port, status="ERROR",
                          days_until_expiry=None, expiry_date=None,
                          issuer=None, subject=None, error=str(e))


def evaluate_status(result: CertResult, warn_days: int, crit_days: int) -> CertResult:
    """Set OK/WARN/CRITICAL based on days until expiry."""
    if result.error:
        result.status = "ERROR"
    elif result.days_until_expiry is not None:
        if result.days_until_expiry <= 0:
            result.status = "CRITICAL"
        elif result.days_until_expiry <= crit_days:
            result.status = "CRITICAL"
        elif result.days_until_expiry <= warn_days:
            result.status = "WARN"
        else:
            result.status = "OK"
    return result


def print_table(results: list[CertResult], warn_days: int) -> None:
    """Print a formatted table of certificate results."""
    RESET  = "\033[0m"
    RED    = "\033[0;31m"
    YELLOW = "\033[1;33m"
    GREEN  = "\033[0;32m"
    CYAN   = "\033[0;36m"

    status_colors = {
        "OK":       GREEN,
        "WARN":     YELLOW,
        "CRITICAL": RED,
        "ERROR":    RED,
    }

    print(f"\n{CYAN}{'━' * 80}{RESET}")
    print(f"{CYAN}  TLS Certificate Expiry Report — {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}{RESET}")
    print(f"{CYAN}{'━' * 80}{RESET}\n")
    print(f"{'HOST:PORT':<35} {'STATUS':<10} {'DAYS LEFT':<12} {'EXPIRY DATE':<25} ISSUER")
    print("-" * 110)

    for r in sorted(results, key=lambda x: (x.days_until_expiry or 9999)):
        color = status_colors.get(r.status, RESET)
        days_str = str(r.days_until_expiry) if r.days_until_expiry is not None else "N/A"
        expiry_str = r.expiry_date or "N/A"
        issuer_short = (r.issuer or r.error or "")[:40]
        hostport = f"{r.host}:{r.port}"
        print(f"{hostport:<35} {color}{r.status:<10}{RESET} {days_str:<12} {expiry_str:<25} {issuer_short}")

    print()

    # Summary
    statuses = [r.status for r in results]
    print(f"Summary: "
          f"{GREEN}{statuses.count('OK')} OK{RESET}  "
          f"{YELLOW}{statuses.count('WARN')} WARN{RESET}  "
          f"{RED}{statuses.count('CRITICAL')} CRITICAL{RESET}  "
          f"{RED}{statuses.count('ERROR')} ERROR{RESET}\n")


def parse_host_line(line: str) -> tuple[str, int]:
    """Parse 'host' or 'host:port' → (host, port)."""
    line = line.strip()
    if not line or line.startswith("#"):
        return "", 0
    if ":" in line:
        parts = line.rsplit(":", 1)
        return parts[0], int(parts[1])
    return line, 443


def main():
    parser = argparse.ArgumentParser(description="TLS Certificate Expiry Checker")
    parser.add_argument("--host",       help="Single host to check")
    parser.add_argument("--port",       type=int, default=443, help="Port (default: 443)")
    parser.add_argument("--hosts",      help="File containing list of hosts (one per line)")
    parser.add_argument("--warn-days",  type=int, default=30, help="Warn if expires within N days")
    parser.add_argument("--crit-days",  type=int, default=7,  help="Critical if expires within N days")
    parser.add_argument("--timeout",    type=int, default=10, help="Connection timeout seconds")
    parser.add_argument("--workers",    type=int, default=10, help="Parallel worker threads")
    parser.add_argument("--json-output",action="store_true",  help="Output as JSON")
    args = parser.parse_args()

    targets: list[tuple[str, int]] = []

    if args.host:
        targets.append((args.host, args.port))
    if args.hosts:
        with open(args.hosts) as f:
            for line in f:
                h, p = parse_host_line(line)
                if h:
                    targets.append((h, p))

    if not targets:
        parser.print_help()
        sys.exit(1)

    results: list[CertResult] = []
    with ThreadPoolExecutor(max_workers=args.workers) as executor:
        futures = {
            executor.submit(get_cert_info, h, p, args.timeout): (h, p)
            for h, p in targets
        }
        for future in as_completed(futures):
            result = future.result()
            result = evaluate_status(result, args.warn_days, args.crit_days)
            results.append(result)

    if args.json_output:
        print(json.dumps([asdict(r) for r in results], indent=2))
    else:
        print_table(results, args.warn_days)

    # Exit code: 0=OK, 1=WARN, 2=CRITICAL/ERROR
    statuses = [r.status for r in results]
    if "CRITICAL" in statuses or "ERROR" in statuses:
        sys.exit(2)
    elif "WARN" in statuses:
        sys.exit(1)
    sys.exit(0)


if __name__ == "__main__":
    main()
