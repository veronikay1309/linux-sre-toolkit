#!/usr/bin/env python3
"""
db_shard_manager.py — MariaDB / MySQL Shard Status & Partition Analysis
=========================================================================
Provides visibility into database sharding topology, partition health,
table fragmentation, and Galera cluster state.

Covers JD concepts: Shards, Partitions, Truncations, DB Administration

Usage:
    python3 db_shard_manager.py --report
    python3 db_shard_manager.py --galera-status
    python3 db_shard_manager.py --partitions --database mydb
    python3 db_shard_manager.py --fragmented --threshold 50
    python3 db_shard_manager.py --truncate --table mydb.old_events --dry-run
"""

import argparse
import json
import sys
from datetime import datetime
from typing import Optional

try:
    import pymysql
    import pymysql.cursors
    HAS_PYMYSQL = True
except ImportError:
    HAS_PYMYSQL = False
    print("⚠ pymysql not found. Install with: pip3 install PyMySQL")

# ─── DB Connection Config ─────────────────────────────────────────────────────
DEFAULT_CONFIG = {
    "host":     "127.0.0.1",
    "port":     3306,
    "user":     "sre_admin",
    "password": "",
    "charset":  "utf8mb4",
    "cursorclass": None,  # Set below
}


def get_connection(host="127.0.0.1", port=3306, user="sre_admin", password="", database=None):
    if not HAS_PYMYSQL:
        print("ERROR: pymysql not installed.")
        sys.exit(1)
    conn = pymysql.connect(
        host=host, port=port, user=user, password=password,
        database=database, charset="utf8mb4",
        cursorclass=pymysql.cursors.DictCursor,
        connect_timeout=10,
    )
    return conn


def fmt_mb(bytes_val: Optional[int]) -> str:
    if bytes_val is None:
        return "N/A"
    return f"{bytes_val / 1024 / 1024:.1f} MB"


# ─── Galera Cluster Status ────────────────────────────────────────────────────
def galera_status(conn) -> None:
    """Show Galera cluster health metrics."""
    RED = "\033[0;31m"; GREEN = "\033[0;32m"; YELLOW = "\033[1;33m"
    CYAN = "\033[0;36m"; RESET = "\033[0m"

    with conn.cursor() as cur:
        cur.execute("SHOW STATUS LIKE 'wsrep%'")
        rows = {r["Variable_name"]: r["Value"] for r in cur.fetchall()}

    key_metrics = [
        ("wsrep_cluster_size",       "Cluster Size",       None),
        ("wsrep_cluster_status",     "Cluster Status",     "Primary"),
        ("wsrep_local_state_comment","Local Node State",   "Synced"),
        ("wsrep_connected",          "Connected",          "ON"),
        ("wsrep_ready",              "Ready",              "ON"),
        ("wsrep_flow_control_paused","Flow Control (0=good)","0"),
        ("wsrep_local_recv_queue",   "Local Recv Queue",   None),
        ("wsrep_cert_deps_distance", "Cert Deps Distance", None),
        ("wsrep_commit_window",      "Commit Window",      None),
    ]

    print(f"\n{CYAN}{'━' * 60}{RESET}")
    print(f"{CYAN}  Galera Cluster Status — {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}{RESET}")
    print(f"{CYAN}{'━' * 60}{RESET}\n")

    for key, label, expected in key_metrics:
        val = rows.get(key, "N/A")
        if expected and val != expected:
            color = RED
        elif expected and val == expected:
            color = GREEN
        else:
            color = YELLOW
        print(f"  {label:<30} {color}{val}{RESET}")
    print()


# ─── Partition Analysis ───────────────────────────────────────────────────────
def list_partitions(conn, database: Optional[str]) -> None:
    """List all partitioned tables with partition stats."""
    CYAN = "\033[0;36m"; RESET = "\033[0m"

    query = """
        SELECT
            table_schema          AS db_name,
            table_name,
            partition_name,
            partition_ordinal_position AS position,
            partition_method,
            partition_expression,
            partition_description,
            table_rows,
            data_length,
            index_length,
            data_free
        FROM information_schema.partitions
        WHERE partition_name IS NOT NULL
    """
    params = []
    if database:
        query += " AND table_schema = %s"
        params.append(database)
    query += " ORDER BY table_schema, table_name, position"

    with conn.cursor() as cur:
        cur.execute(query, params)
        rows = cur.fetchall()

    if not rows:
        print("No partitioned tables found.")
        return

    print(f"\n{CYAN}{'━' * 80}{RESET}")
    print(f"{CYAN}  Partition Analysis{RESET}")
    print(f"{CYAN}{'━' * 80}{RESET}\n")
    print(f"{'DATABASE':<20} {'TABLE':<25} {'PARTITION':<20} {'ROWS':<12} {'DATA':<12} {'FREE'}")
    print("-" * 100)

    for r in rows:
        print(
            f"{r['db_name']:<20} {r['table_name']:<25} {r['partition_name']:<20} "
            f"{str(r['table_rows'] or 0):<12} {fmt_mb(r['data_length']):<12} {fmt_mb(r['data_free'])}"
        )
    print(f"\nTotal partitions found: {len(rows)}\n")


# ─── Fragmentation Report ─────────────────────────────────────────────────────
def fragmented_tables(conn, threshold_mb: int = 50) -> None:
    """Show tables with significant free (fragmented) space."""
    RED = "\033[0;31m"; YELLOW = "\033[1;33m"; RESET = "\033[0m"

    query = f"""
        SELECT
            table_schema,
            table_name,
            engine,
            table_rows,
            data_length,
            index_length,
            data_free,
            ROUND(data_free / (data_length + index_length + 1) * 100, 1) AS frag_pct
        FROM information_schema.tables
        WHERE data_free > {threshold_mb * 1024 * 1024}
          AND table_schema NOT IN ('mysql','information_schema','performance_schema','sys')
        ORDER BY data_free DESC
        LIMIT 30
    """
    with conn.cursor() as cur:
        cur.execute(query)
        rows = cur.fetchall()

    if not rows:
        print(f"✅ No tables with fragmentation > {threshold_mb}MB found.")
        return

    print(f"\n{'━' * 80}")
    print(f"  Fragmented Tables (free space > {threshold_mb}MB)")
    print(f"{'━' * 80}\n")
    print(f"{'DATABASE':<20} {'TABLE':<30} {'ROWS':<12} {'DATA':<12} {'FREE':<12} FRAG%")
    print("-" * 100)

    for r in rows:
        frag_pct = r.get("frag_pct") or 0
        color = RED if frag_pct > 50 else (YELLOW if frag_pct > 20 else RESET)
        print(
            f"{r['table_schema']:<20} {r['table_name']:<30} {str(r['table_rows'] or 0):<12} "
            f"{fmt_mb(r['data_length']):<12} {fmt_mb(r['data_free']):<12} {color}{frag_pct}%{RESET}"
        )
    print()
    print(f"Tip: Run 'OPTIMIZE TABLE <db>.<table>;' to reclaim fragmented space.")
    print(f"     Or use 'ALTER TABLE <db>.<table> ENGINE=InnoDB;' for InnoDB tables.\n")


# ─── Controlled Truncation ───────────────────────────────────────────────────
def truncate_table(conn, table_fqn: str, dry_run: bool = True) -> None:
    """Safely truncate a table with pre-checks and dry-run support."""
    parts = table_fqn.split(".")
    if len(parts) != 2:
        print("ERROR: Table must be in format database.table_name")
        sys.exit(1)

    db, tbl = parts
    YELLOW = "\033[1;33m"; GREEN = "\033[0;32m"; RED = "\033[0;31m"; RESET = "\033[0m"

    with conn.cursor() as cur:
        cur.execute(f"SELECT COUNT(*) AS cnt FROM `{db}`.`{tbl}`")
        row_count = cur.fetchone()["cnt"]
        cur.execute(f"SELECT table_rows, data_length FROM information_schema.tables WHERE table_schema=%s AND table_name=%s", (db, tbl))
        meta = cur.fetchone()

    print(f"\n{YELLOW}{'━' * 60}{RESET}")
    print(f"  Table Truncation — {table_fqn}")
    print(f"{YELLOW}{'━' * 60}{RESET}")
    print(f"  Approximate rows : {meta['table_rows'] or 0:,}")
    print(f"  Exact row count  : {row_count:,}")
    print(f"  Data size        : {fmt_mb(meta['data_length'])}")
    print(f"  Mode             : {'DRY-RUN (no changes)' if dry_run else 'LIVE EXECUTION'}\n")

    if dry_run:
        print(f"{YELLOW}[DRY-RUN] Would execute: TRUNCATE TABLE `{db}`.`{tbl}`;{RESET}")
        print(f"{YELLOW}Re-run with --no-dry-run to execute.{RESET}\n")
        return

    confirm = input(f"{RED}Confirm TRUNCATE `{db}`.`{tbl}` ({row_count:,} rows)? [yes/N]: {RESET}")
    if confirm.lower() != "yes":
        print("Aborted.")
        return

    with conn.cursor() as cur:
        cur.execute(f"TRUNCATE TABLE `{db}`.`{tbl}`")
        conn.commit()

    print(f"{GREEN}✅ Table `{db}`.`{tbl}` truncated successfully.{RESET}\n")


# ─── Full Report ─────────────────────────────────────────────────────────────
def full_report(conn) -> None:
    galera_status(conn)
    fragmented_tables(conn, threshold_mb=20)
    list_partitions(conn, database=None)


def main():
    parser = argparse.ArgumentParser(description="MariaDB Shard & Partition Manager")
    parser.add_argument("--host",       default="127.0.0.1")
    parser.add_argument("--port",       type=int, default=3306)
    parser.add_argument("--user",       default="sre_admin")
    parser.add_argument("--password",   default="")
    parser.add_argument("--database",   help="Filter by database name")
    parser.add_argument("--report",     action="store_true", help="Full health report")
    parser.add_argument("--galera-status", action="store_true", help="Galera cluster status")
    parser.add_argument("--partitions", action="store_true", help="Partition analysis")
    parser.add_argument("--fragmented", action="store_true", help="Fragmented tables report")
    parser.add_argument("--threshold",  type=int, default=50, help="Fragmentation threshold in MB")
    parser.add_argument("--truncate",   help="Fully-qualified table to truncate (db.table)")
    parser.add_argument("--dry-run",    action="store_true", default=True)
    parser.add_argument("--no-dry-run", action="store_true")
    args = parser.parse_args()

    dry_run = not args.no_dry_run

    conn = get_connection(args.host, args.port, args.user, args.password, args.database)

    try:
        if args.report:
            full_report(conn)
        elif args.galera_status:
            galera_status(conn)
        elif args.partitions:
            list_partitions(conn, args.database)
        elif args.fragmented:
            fragmented_tables(conn, args.threshold)
        elif args.truncate:
            truncate_table(conn, args.truncate, dry_run=dry_run)
        else:
            parser.print_help()
    finally:
        conn.close()


if __name__ == "__main__":
    main()
