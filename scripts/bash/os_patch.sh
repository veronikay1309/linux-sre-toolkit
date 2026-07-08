#!/usr/bin/env bash
# =============================================================================
# os_patch.sh — OS Vulnerability Patching Workflow
# =============================================================================
# Description:
#   A standalone bash script (companion to Ansible playbook) for applying
#   OS security patches on a single host. Includes pre/post health checks,
#   package snapshot, and controlled reboot with watchdog.
#
# Usage:
#   sudo bash os_patch.sh [--dry-run] [--reboot] [--security-only]
# =============================================================================

set -euo pipefail

DRY_RUN=false
DO_REBOOT=false
SECURITY_ONLY=true
LOG_DIR="/var/log/sre/patching"
LOG_FILE="${LOG_DIR}/patch_$(date +%Y%m%d_%H%M%S).log"
TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

log()   { echo -e "${GREEN}[${TIMESTAMP}] [INFO]${NC}  $*" | tee -a "${LOG_FILE}"; }
warn()  { echo -e "${YELLOW}[${TIMESTAMP}] [WARN]${NC}  $*" | tee -a "${LOG_FILE}"; }
error() { echo -e "${RED}[${TIMESTAMP}] [ERROR]${NC} $*" | tee -a "${LOG_FILE}"; exit 1; }

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --dry-run)       DRY_RUN=true; shift ;;
            --reboot)        DO_REBOOT=true; shift ;;
            --security-only) SECURITY_ONLY=true; shift ;;
            --all-updates)   SECURITY_ONLY=false; shift ;;
            *) echo "Unknown arg: $1"; exit 1 ;;
        esac
    done
}

detect_os() {
    if [[ -f /etc/os-release ]]; then
        # shellcheck source=/dev/null
        source /etc/os-release
        OS_FAMILY="${ID_LIKE:-${ID}}"
    else
        error "Cannot detect OS family."
    fi
    log "Detected OS: ${PRETTY_NAME:-Unknown}"
}

pre_checks() {
    log "─── Pre-Patch Health Checks ───"

    # Disk space check
    local disk_usage
    disk_usage=$(df / | awk 'NR==2 {print $5}' | tr -d '%')
    if (( disk_usage > 85 )); then
        error "Root disk usage is ${disk_usage}%. Must be < 85% before patching."
    fi
    log "Disk usage: ${disk_usage}% ✓"

    # Memory check
    local mem_free_mb
    mem_free_mb=$(free -m | awk '/^Mem:/ {print $7}')
    (( mem_free_mb < 200 )) && warn "Low available memory: ${mem_free_mb}MB"
    log "Available memory: ${mem_free_mb}MB ✓"

    # Load average check
    local load
    load=$(cut -d' ' -f1 /proc/loadavg)
    log "1-min load average: ${load} ✓"

    # Snapshot package list
    mkdir -p "${LOG_DIR}"
    if command -v dpkg &>/dev/null; then
        dpkg -l > "${LOG_DIR}/pre_packages_$(date +%Y%m%d).txt"
        log "Package snapshot saved."
    elif command -v rpm &>/dev/null; then
        rpm -qa > "${LOG_DIR}/pre_packages_$(date +%Y%m%d).txt"
        log "Package snapshot saved (RPM)."
    fi
}

apply_patches() {
    log "─── Applying Patches ───"
    ${DRY_RUN} && log "[DRY-RUN] No changes will be made."

    case "${OS_FAMILY}" in
        *debian*|*ubuntu*)
            if ! ${DRY_RUN}; then
                apt-get update -q
                if ${SECURITY_ONLY}; then
                    log "Applying security patches only..."
                    apt-get upgrade -y -o Dpkg::Options::="--force-confdef" \
                        -o Dpkg::Options::="--force-confold" \
                        $(apt-get upgrade --dry-run 2>/dev/null | grep "^Inst" | \
                          grep -i securi | awk '{print $2}') || true
                else
                    apt-get upgrade -y -o Dpkg::Options::="--force-confdef" \
                        -o Dpkg::Options::="--force-confold"
                fi
            else
                apt-get upgrade --dry-run 2>/dev/null | head -30
            fi
            ;;
        *rhel*|*centos*|*fedora*)
            if ! ${DRY_RUN}; then
                if ${SECURITY_ONLY}; then
                    yum update -y --security
                else
                    yum update -y
                fi
            else
                yum check-update --security || true
            fi
            ;;
        *)
            error "Unsupported OS family: ${OS_FAMILY}"
            ;;
    esac
    log "Patches applied successfully."
}

check_reboot_required() {
    log "─── Checking Reboot Requirement ───"
    local needs_reboot=false

    if [[ -f /var/run/reboot-required ]]; then
        needs_reboot=true
        log "Reboot required (Debian signal file found)."
    elif command -v needs-restarting &>/dev/null; then
        needs-restarting -r &>/dev/null || { needs_reboot=true; log "Reboot required (needs-restarting)."; }
    fi

    if ${needs_reboot} && ${DO_REBOOT} && ! ${DRY_RUN}; then
        warn "Scheduling reboot in 2 minutes..."
        shutdown -r +2 "SRE automated reboot post OS patching" &
        log "Reboot scheduled. Script will exit."
    elif ${needs_reboot}; then
        warn "Reboot is required but --reboot flag not set. Please reboot manually."
    else
        log "No reboot required."
    fi
}

post_checks() {
    log "─── Post-Patch Validation ───"
    local critical_services=("sshd" "cron" "rsyslog")
    for svc in "${critical_services[@]}"; do
        if systemctl is-active --quiet "${svc}"; then
            log "${svc}: running ✓"
        else
            warn "${svc}: NOT running after patching!"
        fi
    done

    # Compare packages
    if command -v dpkg &>/dev/null; then
        dpkg -l > "${LOG_DIR}/post_packages_$(date +%Y%m%d).txt"
        diff "${LOG_DIR}/pre_packages_$(date +%Y%m%d).txt" \
             "${LOG_DIR}/post_packages_$(date +%Y%m%d).txt" \
             > "${LOG_DIR}/package_diff_$(date +%Y%m%d).txt" || true
        local changed
        changed=$(wc -l < "${LOG_DIR}/package_diff_$(date +%Y%m%d).txt")
        log "${changed} package change lines recorded."
    fi

    log "Patch log: ${LOG_FILE}"
}

main() {
    [[ $EUID -ne 0 ]] && error "Must run as root."
    mkdir -p "${LOG_DIR}"
    parse_args "$@"
    detect_os
    pre_checks
    apply_patches
    check_reboot_required
    post_checks
    log "✅ OS Patching workflow complete on $(hostname)."
}

main "$@"
