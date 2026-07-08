#!/usr/bin/env bash
# =============================================================================
# nginx_rollout.sh — Nginx Proxy Config Validation & Rollout
# =============================================================================
# Description:
#   Validates, backs up, deploys, and gracefully reloads Nginx config.
#   Supports staged rollout with automatic rollback on failure.
#
# Usage:
#   sudo bash nginx_rollout.sh --config /path/to/nginx.conf
#   sudo bash nginx_rollout.sh --rollback
#   sudo bash nginx_rollout.sh --status
# =============================================================================

set -euo pipefail

NGINX_CONF_DIR="/etc/nginx"
BACKUP_DIR="/var/backup/nginx"
LOG_FILE="/var/log/sre/nginx_rollout.log"
TIMESTAMP=$(date '+%Y-%m-%d %H:%M%S')
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

log()   { echo -e "${GREEN}[${TIMESTAMP}] [INFO]${NC}  $*" | tee -a "${LOG_FILE}"; }
warn()  { echo -e "${YELLOW}[${TIMESTAMP}] [WARN]${NC}  $*" | tee -a "${LOG_FILE}"; }
error() { echo -e "${RED}[${TIMESTAMP}] [ERROR]${NC} $*" | tee -a "${LOG_FILE}"; exit 1; }

check_root() { [[ $EUID -ne 0 ]] && error "Run as root."; }

show_status() {
    log "Nginx service status:"
    systemctl status nginx --no-pager || true
    echo ""
    log "Nginx version: $(nginx -v 2>&1)"
    log "Active config test:"
    nginx -t 2>&1 | tee -a "${LOG_FILE}" || true
}

backup_config() {
    local backup_file="${BACKUP_DIR}/nginx_backup_$(date +%Y%m%d_%H%M%S).tar.gz"
    mkdir -p "${BACKUP_DIR}"
    tar -czf "${backup_file}" -C / etc/nginx
    log "Config backed up to: ${backup_file}"
    echo "${backup_file}"
}

deploy_config() {
    local new_config="$1"

    [[ ! -f "${new_config}" ]] && error "Config file not found: ${new_config}"

    log "Validating new config: ${new_config}"
    nginx -t -c "${new_config}" 2>&1 | tee -a "${LOG_FILE}" || \
        error "Nginx config validation FAILED. Aborting rollout."

    # Backup current config
    local backup_path
    backup_path=$(backup_config)

    log "Deploying new config to ${NGINX_CONF_DIR}/nginx.conf..."
    cp "${new_config}" "${NGINX_CONF_DIR}/nginx.conf"

    log "Validating deployed config..."
    if ! nginx -t 2>&1 | tee -a "${LOG_FILE}"; then
        warn "Deployed config failed. Initiating rollback..."
        rollback "${backup_path}"
        error "Rollback completed. Investigate config issue."
    fi

    log "Reloading Nginx gracefully..."
    systemctl reload nginx

    sleep 3
    if systemctl is-active --quiet nginx; then
        log "✅ Nginx config deployed and reloaded successfully."
    else
        warn "Nginx is not active after reload. Initiating rollback..."
        rollback "${backup_path}"
        error "Nginx down after reload. Rolled back."
    fi
}

rollback() {
    local backup_path="${1:-}"
    if [[ -z "${backup_path}" ]]; then
        # Find latest backup
        backup_path=$(ls -t "${BACKUP_DIR}"/nginx_backup_*.tar.gz 2>/dev/null | head -1)
        [[ -z "${backup_path}" ]] && error "No backups found in ${BACKUP_DIR}."
    fi

    warn "Rolling back from: ${backup_path}"
    tar -xzf "${backup_path}" -C / --overwrite
    nginx -t || error "Rolled-back config still invalid!"
    systemctl reload nginx
    log "✅ Rollback complete."
}

main() {
    check_root
    mkdir -p "$(dirname "${LOG_FILE}")" "${BACKUP_DIR}"

    [[ $# -eq 0 ]] && { show_status; exit 0; }

    case "$1" in
        --config)   [[ -z "${2:-}" ]] && error "Specify config path"; deploy_config "$2" ;;
        --rollback) rollback "" ;;
        --status)   show_status ;;
        *) echo "Usage: $0 --config <path> | --rollback | --status"; exit 1 ;;
    esac
}

main "$@"
