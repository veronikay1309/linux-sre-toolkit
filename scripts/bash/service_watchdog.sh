#!/usr/bin/env bash
# =============================================================================
# service_watchdog.sh — systemd Service Health Monitor & Auto-Restart
# =============================================================================
# Description:
#   Monitors a list of critical systemd services. If a service is found
#   inactive/failed, it attempts a restart and sends an alert. Designed
#   to run as a cron job every 2-5 minutes for high-availability operations.
#
# Usage:
#   bash service_watchdog.sh [--services "nginx mariadb rabbitmq"] [--alert-email ops@company.com]
#   bash service_watchdog.sh --config /etc/sre/watchdog.conf
#
# Cron:
#   */2 * * * * /opt/sre/scripts/service_watchdog.sh >> /var/log/sre/watchdog.log 2>&1
# =============================================================================

set -euo pipefail

# ─── Config Defaults ─────────────────────────────────────────────────────────
SERVICES_TO_WATCH=(
    "nginx"
    "mariadb"
    "rabbitmq-server"
    "elasticsearch"
    "aerospike"
    "sshd"
    "cron"
    "rsyslog"
)
ALERT_EMAIL=""
MAX_RESTART_ATTEMPTS=3
RESTART_COOLDOWN_SECONDS=30
LOG_FILE="/var/log/sre/watchdog.log"
STATE_DIR="/var/run/sre/watchdog"
SLACK_WEBHOOK_URL="${SLACK_WEBHOOK_URL:-}"  # Optional: set as env var

# ─── Colors ──────────────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'
TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')
HOSTNAME=$(hostname -f)

# ─── Logging ─────────────────────────────────────────────────────────────────
log()   { echo "[${TIMESTAMP}] [INFO]  $*" | tee -a "${LOG_FILE}"; }
warn()  { echo "[${TIMESTAMP}] [WARN]  $*" | tee -a "${LOG_FILE}"; }
alert() { echo "[${TIMESTAMP}] [ALERT] $*" | tee -a "${LOG_FILE}"; }
ok()    { echo "[${TIMESTAMP}] [OK]    $*" | tee -a "${LOG_FILE}"; }

# ─── Setup ───────────────────────────────────────────────────────────────────
setup() {
    mkdir -p "$(dirname "${LOG_FILE}")" "${STATE_DIR}"
}

# ─── Alert via Email ─────────────────────────────────────────────────────────
send_email_alert() {
    local service="$1"
    local status="$2"
    local action="$3"

    if [[ -n "${ALERT_EMAIL}" ]] && command -v mail &>/dev/null; then
        echo "Service ${service} on ${HOSTNAME} is ${status}. Action: ${action}." | \
            mail -s "[SRE ALERT] ${service} ${status} on ${HOSTNAME}" "${ALERT_EMAIL}"
        log "Email alert sent to ${ALERT_EMAIL} for ${service}"
    fi
}

# ─── Alert via Slack ─────────────────────────────────────────────────────────
send_slack_alert() {
    local service="$1"
    local status="$2"
    local action="$3"

    if [[ -n "${SLACK_WEBHOOK_URL}" ]] && command -v curl &>/dev/null; then
        local color="danger"
        [[ "${status}" == "recovered" ]] && color="good"
        curl -s -X POST "${SLACK_WEBHOOK_URL}" \
            -H 'Content-Type: application/json' \
            -d "{
                \"attachments\": [{
                    \"color\": \"${color}\",
                    \"title\": \"[SRE Watchdog] Service Alert on ${HOSTNAME}\",
                    \"text\": \"Service *${service}* is *${status}*. Action: ${action}\",
                    \"footer\": \"$(date '+%Y-%m-%d %H:%M:%S')\"
                }]
            }" &>/dev/null
    fi
}

# ─── Get Restart Attempt Count ───────────────────────────────────────────────
get_restart_count() {
    local service="$1"
    local state_file="${STATE_DIR}/${service}.count"
    if [[ -f "${state_file}" ]]; then
        cat "${state_file}"
    else
        echo "0"
    fi
}

increment_restart_count() {
    local service="$1"
    local count
    count=$(get_restart_count "${service}")
    echo $((count + 1)) > "${STATE_DIR}/${service}.count"
}

reset_restart_count() {
    local service="$1"
    rm -f "${STATE_DIR}/${service}.count"
}

# ─── Check & Restart Service ─────────────────────────────────────────────────
check_service() {
    local service="$1"

    if systemctl is-active --quiet "${service}"; then
        ok "${service} is running."
        reset_restart_count "${service}"
        return 0
    fi

    local status
    status=$(systemctl is-active "${service}" 2>/dev/null || echo "unknown")
    alert "${service} is ${status} on ${HOSTNAME}!"

    local restart_count
    restart_count=$(get_restart_count "${service}")

    if (( restart_count >= MAX_RESTART_ATTEMPTS )); then
        alert "${service} has failed ${restart_count} times. Manual intervention required!"
        send_email_alert "${service}" "CRITICALLY FAILED (${restart_count} attempts)" "MANUAL INTERVENTION NEEDED"
        send_slack_alert "${service}" "CRITICALLY FAILED (${restart_count} attempts)" "MANUAL INTERVENTION NEEDED"
        return 1
    fi

    warn "Attempting restart of ${service} (attempt $((restart_count + 1))/${MAX_RESTART_ATTEMPTS})..."
    
    if systemctl restart "${service}"; then
        sleep "${RESTART_COOLDOWN_SECONDS}"
        if systemctl is-active --quiet "${service}"; then
            log "${service} successfully restarted!"
            reset_restart_count "${service}"
            send_email_alert "${service}" "recovered" "Auto-restarted successfully"
            send_slack_alert "${service}" "recovered" "Auto-restarted successfully"
        else
            increment_restart_count "${service}"
            alert "${service} restart failed. Count: $((restart_count + 1))"
            send_email_alert "${service}" "FAILED to restart" "Restart attempt $((restart_count + 1)) failed"
            send_slack_alert "${service}" "FAILED to restart" "Restart attempt $((restart_count + 1)) failed"
        fi
    else
        increment_restart_count "${service}"
        alert "systemctl restart ${service} returned non-zero exit code."
        send_email_alert "${service}" "restart command failed" "Exit code non-zero"
        send_slack_alert "${service}" "restart command failed" "Exit code non-zero"
    fi
}

# ─── Parse Args ──────────────────────────────────────────────────────────────
parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --services)
                IFS=' ' read -r -a SERVICES_TO_WATCH <<< "$2"
                shift 2
                ;;
            --alert-email)
                ALERT_EMAIL="$2"
                shift 2
                ;;
            --config)
                # shellcheck source=/dev/null
                source "$2"
                shift 2
                ;;
            *)
                echo "Unknown argument: $1"
                exit 1
                ;;
        esac
    done
}

# ─── Main ────────────────────────────────────────────────────────────────────
main() {
    parse_args "$@"
    setup

    log "━━━━━ Service Watchdog Starting — $(hostname) ━━━━━"
    log "Monitoring ${#SERVICES_TO_WATCH[@]} services: ${SERVICES_TO_WATCH[*]}"

    local failed_count=0
    for service in "${SERVICES_TO_WATCH[@]}"; do
        # Skip if service unit doesn't exist on this host
        if ! systemctl list-unit-files "${service}.service" &>/dev/null; then
            warn "${service} not found on this host — skipping."
            continue
        fi
        check_service "${service}" || (( failed_count++ )) || true
    done

    log "━━━━━ Watchdog Cycle Complete — ${failed_count} issues found ━━━━━"
}

main "$@"
