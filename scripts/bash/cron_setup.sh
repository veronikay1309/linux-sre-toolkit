#!/usr/bin/env bash
# =============================================================================
# cron_setup.sh — SRE Cron Job Management & Installation
# =============================================================================
# Description:
#   Installs, lists, and removes SRE automation cron jobs.
#   All jobs are installed under the sre system user or root.
#
# Usage:
#   sudo bash cron_setup.sh --install-all
#   sudo bash cron_setup.sh --list
#   sudo bash cron_setup.sh --remove-all
#   sudo bash cron_setup.sh --install watchdog
# =============================================================================

set -euo pipefail

SCRIPT_BASE="/opt/sre/scripts"
LOG_BASE="/var/log/sre"
TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')

log() { echo "[${TIMESTAMP}] $*"; }

# ─── Cron Job Definitions ────────────────────────────────────────────────────
# Format: "name|schedule|command"
declare -A CRON_JOBS=(
    ["watchdog"]="*/2 * * * * root bash ${SCRIPT_BASE}/bash/service_watchdog.sh >> ${LOG_BASE}/watchdog.log 2>&1"
    ["tls_check"]="0 8 * * * root python3 ${SCRIPT_BASE}/python/tls_cert_checker.py --warn-days 30 >> ${LOG_BASE}/tls_check.log 2>&1"
    ["dns_check"]="*/15 * * * * root python3 ${SCRIPT_BASE}/python/dns_health_check.py >> ${LOG_BASE}/dns_check.log 2>&1"
    ["dist_health"]="*/5 * * * * root python3 ${SCRIPT_BASE}/python/distributed_health.py --all >> ${LOG_BASE}/dist_health.log 2>&1"
    ["db_shard_report"]="0 6 * * * root python3 ${SCRIPT_BASE}/python/db_shard_manager.py --report >> ${LOG_BASE}/db_shards.log 2>&1"
    ["log_cleanup"]="0 2 * * 0 root find ${LOG_BASE} -name '*.log' -mtime +30 -delete && find ${LOG_BASE} -name '*.gz' -mtime +60 -delete"
    ["disk_check"]="*/10 * * * * root df -h | awk '\$5 > \"85%\" {print \"ALERT: \" \$6 \" at \" \$5}' >> ${LOG_BASE}/disk_alerts.log"
)

install_job() {
    local name="$1"
    local cron_line="${CRON_JOBS[$name]}"
    local cron_file="/etc/cron.d/sre-${name}"

    cat > "${cron_file}" <<EOF
# SRE Automation: ${name}
# Installed by cron_setup.sh on ${TIMESTAMP}
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin

${cron_line}
EOF
    chmod 644 "${cron_file}"
    log "Installed cron job: ${name} → ${cron_file}"
}

install_all() {
    log "Installing all SRE cron jobs..."
    for name in "${!CRON_JOBS[@]}"; do
        install_job "${name}"
    done
    log "✅ All cron jobs installed."
}

list_jobs() {
    log "Installed SRE cron jobs:"
    echo "─────────────────────────────────────────────────────────"
    ls -1 /etc/cron.d/sre-* 2>/dev/null | while read -r f; do
        echo "  $(basename "${f}")"
        grep -v '^#\|^$\|^SHELL\|^PATH' "${f}" | head -2
        echo ""
    done
    echo "─────────────────────────────────────────────────────────"
}

remove_all() {
    log "Removing all SRE cron jobs..."
    rm -f /etc/cron.d/sre-*
    log "✅ All SRE cron jobs removed."
}

main() {
    [[ $EUID -ne 0 ]] && { echo "Run as root."; exit 1; }
    mkdir -p "${LOG_BASE}"

    case "${1:-}" in
        --install-all)  install_all ;;
        --install)      [[ -z "${2:-}" ]] && { echo "Specify job name."; exit 1; }
                        [[ -z "${CRON_JOBS[${2}]+x}" ]] && { echo "Unknown job: $2. Available: ${!CRON_JOBS[*]}"; exit 1; }
                        install_job "$2" ;;
        --list)         list_jobs ;;
        --remove-all)   remove_all ;;
        *)              echo "Usage: $0 --install-all | --install <name> | --list | --remove-all"; exit 1 ;;
    esac
}

main "$@"
