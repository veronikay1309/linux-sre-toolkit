#!/usr/bin/env bash
# =============================================================================
# firewall_rules.sh — iptables / nftables Firewall Rule Management
# =============================================================================
# Description:
#   Manages Linux firewall rules for production infrastructure.
#   Supports iptables (legacy) and nftables (modern).
#   Provides commands for: status, apply production ruleset,
#   open/close specific ports, and flush all rules (emergency).
#
# Usage:
#   sudo bash firewall_rules.sh --status
#   sudo bash firewall_rules.sh --apply-production
#   sudo bash firewall_rules.sh --open-port 8080 tcp
#   sudo bash firewall_rules.sh --close-port 23 tcp
#   sudo bash firewall_rules.sh --block-ip 203.0.113.50
#   sudo bash firewall_rules.sh --flush-emergency  (WARNING: opens all ports!)
# =============================================================================

set -euo pipefail

LOG_FILE="/var/log/sre/firewall.log"
TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'

log()   { echo -e "${GREEN}[${TIMESTAMP}] [INFO]${NC}  $*" | tee -a "${LOG_FILE}"; }
warn()  { echo -e "${YELLOW}[${TIMESTAMP}] [WARN]${NC}  $*" | tee -a "${LOG_FILE}"; }
error() { echo -e "${RED}[${TIMESTAMP}] [ERROR]${NC} $*" | tee -a "${LOG_FILE}"; exit 1; }

check_root() { [[ $EUID -ne 0 ]] && error "Root required."; }

detect_fw_tool() {
    if command -v nft &>/dev/null; then
        FW_TOOL="nftables"
    elif command -v iptables &>/dev/null; then
        FW_TOOL="iptables"
    else
        error "Neither nftables nor iptables found."
    fi
    log "Using firewall backend: ${FW_TOOL}"
}

show_status() {
    echo -e "\n${CYAN}══════════════════ Firewall Status ══════════════════${NC}"
    if [[ "${FW_TOOL}" == "nftables" ]]; then
        nft list ruleset
    else
        iptables -L -n -v --line-numbers
        echo -e "\n--- NAT Table ---"
        iptables -t nat -L -n -v
    fi
}

# Production ruleset: deny all inbound, allow specific ports + established
apply_production_ruleset() {
    log "Applying production firewall ruleset..."

    if [[ "${FW_TOOL}" == "iptables" ]]; then
        # Flush existing rules
        iptables -F
        iptables -X
        iptables -Z

        # Default policies: DROP inbound, ACCEPT outbound + forwarding
        iptables -P INPUT DROP
        iptables -P FORWARD DROP
        iptables -P OUTPUT ACCEPT

        # Allow loopback
        iptables -A INPUT -i lo -j ACCEPT

        # Allow established/related connections
        iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

        # Allow SSH (restrict to management CIDR in production)
        iptables -A INPUT -p tcp --dport 22 -m conntrack --ctstate NEW -j ACCEPT

        # Allow HTTP / HTTPS
        iptables -A INPUT -p tcp --dport 80 -j ACCEPT
        iptables -A INPUT -p tcp --dport 443 -j ACCEPT

        # Allow MariaDB Galera cluster ports (internal network only)
        iptables -A INPUT -p tcp --dport 3306 -s 192.168.1.0/24 -j ACCEPT  # MySQL
        iptables -A INPUT -p tcp --dport 4567 -s 192.168.1.0/24 -j ACCEPT  # Galera
        iptables -A INPUT -p tcp --dport 4568 -s 192.168.1.0/24 -j ACCEPT  # IST
        iptables -A INPUT -p tcp --dport 4444 -s 192.168.1.0/24 -j ACCEPT  # SST

        # Allow Elasticsearch (internal)
        iptables -A INPUT -p tcp --dport 9200 -s 192.168.1.0/24 -j ACCEPT
        iptables -A INPUT -p tcp --dport 9300 -s 192.168.1.0/24 -j ACCEPT

        # Allow RabbitMQ (internal)
        iptables -A INPUT -p tcp --dport 5672 -s 192.168.1.0/24 -j ACCEPT
        iptables -A INPUT -p tcp --dport 15672 -s 192.168.1.0/24 -j ACCEPT  # Management UI

        # Allow Aerospike (internal)
        iptables -A INPUT -p tcp --dport 3000 -s 192.168.1.0/24 -j ACCEPT

        # Allow ICMP ping
        iptables -A INPUT -p icmp --icmp-type echo-request -j ACCEPT

        # Log and drop everything else
        iptables -A INPUT -m limit --limit 5/min -j LOG --log-prefix "iptables-DROP: " --log-level 7
        iptables -A INPUT -j DROP

        # Save rules
        if command -v iptables-save &>/dev/null; then
            iptables-save > /etc/iptables/rules.v4 2>/dev/null || \
            iptables-save > /etc/sysconfig/iptables 2>/dev/null || \
            warn "Could not persist iptables rules. Install iptables-persistent."
        fi
    fi

    log "✅ Production firewall ruleset applied."
}

open_port() {
    local port="$1"
    local proto="${2:-tcp}"
    log "Opening port ${port}/${proto}..."
    if [[ "${FW_TOOL}" == "iptables" ]]; then
        iptables -I INPUT -p "${proto}" --dport "${port}" -j ACCEPT
    else
        nft add rule inet filter input "${proto}" dport "${port}" accept
    fi
    log "Port ${port}/${proto} opened."
}

close_port() {
    local port="$1"
    local proto="${2:-tcp}"
    log "Closing port ${port}/${proto}..."
    if [[ "${FW_TOOL}" == "iptables" ]]; then
        iptables -D INPUT -p "${proto}" --dport "${port}" -j ACCEPT 2>/dev/null || \
            warn "Rule for port ${port}/${proto} not found."
    else
        warn "Remove specific nftables rule manually: nft delete rule ..."
    fi
    log "Port ${port}/${proto} closed."
}

block_ip() {
    local ip="$1"
    log "Blocking IP: ${ip}..."
    if [[ "${FW_TOOL}" == "iptables" ]]; then
        iptables -I INPUT -s "${ip}" -j DROP
        iptables -I OUTPUT -d "${ip}" -j DROP
    else
        nft add rule inet filter input ip saddr "${ip}" drop
    fi
    log "✅ IP ${ip} blocked."
}

flush_emergency() {
    warn "⚠️  EMERGENCY FLUSH — All firewall rules being removed. All ports now OPEN."
    if [[ "${FW_TOOL}" == "iptables" ]]; then
        iptables -F
        iptables -P INPUT ACCEPT
        iptables -P FORWARD ACCEPT
        iptables -P OUTPUT ACCEPT
    else
        nft flush ruleset
    fi
    warn "Firewall flushed. Re-apply rules immediately."
}

main() {
    check_root
    mkdir -p "$(dirname "${LOG_FILE}")"
    detect_fw_tool

    [[ $# -eq 0 ]] && { show_status; exit 0; }

    case "$1" in
        --status)              show_status ;;
        --apply-production)    apply_production_ruleset ;;
        --open-port)           [[ $# -lt 2 ]] && error "Usage: --open-port <port> [tcp|udp]"; open_port "$2" "${3:-tcp}" ;;
        --close-port)          [[ $# -lt 2 ]] && error "Usage: --close-port <port> [tcp|udp]"; close_port "$2" "${3:-tcp}" ;;
        --block-ip)            [[ $# -lt 2 ]] && error "Usage: --block-ip <ip>"; block_ip "$2" ;;
        --flush-emergency)     flush_emergency ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
}

main "$@"
