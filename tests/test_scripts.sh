#!/usr/bin/env bash
# =============================================================================
# test_scripts.sh — Unit Tests for SRE Bash Scripts
# =============================================================================
# Tests basic functionality, argument parsing, and error handling.
# Does NOT make production changes (uses --dry-run / --status flags only).
#
# Usage: bash tests/test_scripts.sh
# =============================================================================

set -uo pipefail

PASS=0
FAIL=0
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/bash"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

assert_exit_0() {
    local test_name="$1"; shift
    if "$@" &>/dev/null; then
        echo -e "${GREEN}✓ PASS${NC} — ${test_name}"
        (( PASS++ )) || true
    else
        echo -e "${RED}✗ FAIL${NC} — ${test_name} (expected exit 0)"
        (( FAIL++ )) || true
    fi
}

assert_exit_nonzero() {
    local test_name="$1"; shift
    if ! "$@" &>/dev/null; then
        echo -e "${GREEN}✓ PASS${NC} — ${test_name}"
        (( PASS++ )) || true
    else
        echo -e "${RED}✗ FAIL${NC} — ${test_name} (expected non-zero exit)"
        (( FAIL++ )) || true
    fi
}

assert_output_contains() {
    local test_name="$1"
    local expected="$2"; shift 2
    local output
    output=$("$@" 2>&1) || true
    if echo "${output}" | grep -q "${expected}"; then
        echo -e "${GREEN}✓ PASS${NC} — ${test_name}"
        (( PASS++ )) || true
    else
        echo -e "${RED}✗ FAIL${NC} — ${test_name} (expected '${expected}' in output)"
        echo "  Output was: ${output:0:200}"
        (( FAIL++ )) || true
    fi
}

echo ""
echo "════════════════════════════════════════════════════"
echo "  SRE Bash Script Test Suite"
echo "════════════════════════════════════════════════════"
echo ""

# ─── lvm_manager.sh Tests ────────────────────────────────────────────────────
echo "${YELLOW}[ lvm_manager.sh ]${NC}"

# Must fail without root
assert_exit_nonzero "lvm_manager: fails without root" \
    bash "${SCRIPT_DIR}/lvm_manager.sh" --status

# Usage message on unknown flag
assert_output_contains "lvm_manager: shows usage on bad flag" "Usage" \
    bash "${SCRIPT_DIR}/lvm_manager.sh" --unknown-flag 2>&1 || true

# ─── service_watchdog.sh Tests ───────────────────────────────────────────────
echo ""
echo "${YELLOW}[ service_watchdog.sh ]${NC}"

# Confirm script is syntactically valid
assert_exit_0 "service_watchdog: bash syntax check" \
    bash -n "${SCRIPT_DIR}/service_watchdog.sh"

# ─── os_patch.sh Tests ───────────────────────────────────────────────────────
echo ""
echo "${YELLOW}[ os_patch.sh ]${NC}"

assert_exit_0 "os_patch: bash syntax check" \
    bash -n "${SCRIPT_DIR}/os_patch.sh"

# Must fail without root
assert_exit_nonzero "os_patch: fails without root" \
    bash "${SCRIPT_DIR}/os_patch.sh" --dry-run

# ─── firewall_rules.sh Tests ─────────────────────────────────────────────────
echo ""
echo "${YELLOW}[ firewall_rules.sh ]${NC}"

assert_exit_0 "firewall_rules: bash syntax check" \
    bash -n "${SCRIPT_DIR}/firewall_rules.sh"

assert_exit_nonzero "firewall_rules: fails without root" \
    bash "${SCRIPT_DIR}/firewall_rules.sh" --status

# ─── nginx_rollout.sh Tests ──────────────────────────────────────────────────
echo ""
echo "${YELLOW}[ nginx_rollout.sh ]${NC}"

assert_exit_0 "nginx_rollout: bash syntax check" \
    bash -n "${SCRIPT_DIR}/nginx_rollout.sh"

assert_exit_nonzero "nginx_rollout: fails without root" \
    bash "${SCRIPT_DIR}/nginx_rollout.sh" --status

# ─── cron_setup.sh Tests ─────────────────────────────────────────────────────
echo ""
echo "${YELLOW}[ cron_setup.sh ]${NC}"

assert_exit_0 "cron_setup: bash syntax check" \
    bash -n "${SCRIPT_DIR}/cron_setup.sh"

assert_exit_nonzero "cron_setup: fails without root" \
    bash "${SCRIPT_DIR}/cron_setup.sh" --list

# ─── Python Script Syntax Tests ──────────────────────────────────────────────
echo ""
echo "${YELLOW}[ Python Script Syntax ]${NC}"

PYTHON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/python"

for script in tls_cert_checker.py dns_health_check.py db_shard_manager.py distributed_health.py; do
    assert_exit_0 "${script}: Python syntax check" \
        python3 -m py_compile "${PYTHON_DIR}/${script}"
done

# ─── Python Script Help Tests ────────────────────────────────────────────────
echo ""
echo "${YELLOW}[ Python Script --help ]${NC}"

assert_exit_nonzero "tls_cert_checker: exits 1 with no args (prints help)" \
    python3 "${PYTHON_DIR}/tls_cert_checker.py"

assert_exit_nonzero "dns_health_check: exits 1 with no args (prints help)" \
    python3 "${PYTHON_DIR}/dns_health_check.py"

# ─── Summary ─────────────────────────────────────────────────────────────────
echo ""
echo "════════════════════════════════════════════════════"
echo -e "  Results: ${GREEN}${PASS} passed${NC}  ${RED}${FAIL} failed${NC}"
echo "════════════════════════════════════════════════════"
echo ""

[[ $FAIL -eq 0 ]] && exit 0 || exit 1
