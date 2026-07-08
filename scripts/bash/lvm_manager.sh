#!/usr/bin/env bash
# =============================================================================
# lvm_manager.sh — LVM Disk & Volume Group Management
# =============================================================================
# Description:
#   Provides a CLI interface for common LVM operations:
#   - Status reporting for PVs, VGs, and LVs
#   - Extending LVs with automatic filesystem resize
#   - Creating new PV/VG/LV from a raw disk
#   - Snapshot creation for backup purposes
#
# Usage:
#   sudo bash lvm_manager.sh --status
#   sudo bash lvm_manager.sh --extend /dev/sdb vg_data lv_data +10G
#   sudo bash lvm_manager.sh --create /dev/sdc vg_new lv_new 20G /mnt/data
#   sudo bash lvm_manager.sh --snapshot lv_data vg_data snap_backup 5G
#
# Requirements: lvm2 package, root privileges
# =============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

LOG_FILE="/var/log/sre/lvm_manager.log"
TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')

# ─── Logging ─────────────────────────────────────────────────────────────────
log() {
    echo -e "${GREEN}[${TIMESTAMP}] [INFO]${NC} $*" | tee -a "${LOG_FILE}"
}

warn() {
    echo -e "${YELLOW}[${TIMESTAMP}] [WARN]${NC} $*" | tee -a "${LOG_FILE}"
}

error() {
    echo -e "${RED}[${TIMESTAMP}] [ERROR]${NC} $*" | tee -a "${LOG_FILE}"
    exit 1
}

# ─── Prerequisite Checks ─────────────────────────────────────────────────────
check_root() {
    [[ $EUID -ne 0 ]] && error "This script must be run as root."
}

check_deps() {
    local deps=(pvdisplay vgdisplay lvdisplay pvcreate vgcreate lvcreate lvextend pvs vgs lvs)
    for dep in "${deps[@]}"; do
        command -v "${dep}" &>/dev/null || error "Required command '${dep}' not found. Install lvm2."
    done
}

ensure_log_dir() {
    mkdir -p "$(dirname "${LOG_FILE}")"
}

# ─── Status ──────────────────────────────────────────────────────────────────
show_status() {
    echo -e "\n${CYAN}════════════════════════════════════════${NC}"
    echo -e "${CYAN}       LVM Status Report — $(hostname)  ${NC}"
    echo -e "${CYAN}════════════════════════════════════════${NC}\n"

    echo -e "${YELLOW}[ Physical Volumes ]${NC}"
    pvs --units g --separator '|' --noheadings -o pv_name,vg_name,pv_size,pv_free | \
        column -t -s '|' -N "PV,VG,Size(GB),Free(GB)"

    echo -e "\n${YELLOW}[ Volume Groups ]${NC}"
    vgs --units g --separator '|' --noheadings -o vg_name,pv_count,lv_count,vg_size,vg_free | \
        column -t -s '|' -N "VG,PVs,LVs,Size(GB),Free(GB)"

    echo -e "\n${YELLOW}[ Logical Volumes ]${NC}"
    lvs --units g --separator '|' --noheadings -o lv_name,vg_name,lv_size,lv_attr | \
        column -t -s '|' -N "LV,VG,Size(GB),Attr"

    echo -e "\n${YELLOW}[ Filesystem Usage ]${NC}"
    df -hT | grep -E "^/dev/mapper|^/dev/sd" || echo "No mounted LVM volumes found."
    echo ""
}

# ─── Extend LV ───────────────────────────────────────────────────────────────
extend_lv() {
    local disk="$1"
    local vg_name="$2"
    local lv_name="$3"
    local extend_size="$4"  # e.g. +10G or +100%FREE

    log "Starting LV extension: ${lv_name} in ${vg_name} by ${extend_size}"

    # Validate LV exists
    lvdisplay "/dev/${vg_name}/${lv_name}" &>/dev/null || \
        error "LV /dev/${vg_name}/${lv_name} does not exist."

    # Add disk to PV and extend VG if a disk is provided
    if [[ -b "${disk}" ]]; then
        log "Preparing disk ${disk} as PV..."
        if ! pvdisplay "${disk}" &>/dev/null; then
            pvcreate "${disk}" && log "PV created on ${disk}"
        else
            log "${disk} is already a PV."
        fi

        log "Extending VG ${vg_name} with ${disk}..."
        vgextend "${vg_name}" "${disk}" || warn "vgextend may have already been done."
    fi

    # Extend the LV
    log "Extending LV /dev/${vg_name}/${lv_name} by ${extend_size}..."
    lvextend -L "${extend_size}" "/dev/${vg_name}/${lv_name}" || \
        error "lvextend failed."

    # Resize the filesystem
    local dev_path="/dev/${vg_name}/${lv_name}"
    local fs_type
    fs_type=$(blkid -o value -s TYPE "${dev_path}" 2>/dev/null || echo "unknown")

    case "${fs_type}" in
        ext4|ext3|ext2)
            log "Resizing ext filesystem on ${dev_path}..."
            resize2fs "${dev_path}"
            ;;
        xfs)
            local mount_point
            mount_point=$(findmnt -n -o TARGET "${dev_path}" 2>/dev/null || echo "")
            if [[ -n "${mount_point}" ]]; then
                log "Resizing XFS filesystem at ${mount_point}..."
                xfs_growfs "${mount_point}"
            else
                error "XFS volume is not mounted. Mount it first to resize."
            fi
            ;;
        *)
            warn "Unknown filesystem '${fs_type}'. Resize manually."
            ;;
    esac

    log "✅ LV extension complete."
    show_status
}

# ─── Create new PV → VG → LV ─────────────────────────────────────────────────
create_lv() {
    local disk="$1"
    local vg_name="$2"
    local lv_name="$3"
    local lv_size="$4"   # e.g. 20G
    local mount_point="$5"

    log "Creating LVM stack: ${disk} → VG:${vg_name} → LV:${lv_name} (${lv_size})"

    [[ -b "${disk}" ]] || error "Disk ${disk} does not exist or is not a block device."
    pvdisplay "${disk}" &>/dev/null && error "${disk} is already a PV. Use --extend instead."

    pvcreate "${disk}" && log "PV created: ${disk}"
    vgcreate "${vg_name}" "${disk}" && log "VG created: ${vg_name}"
    lvcreate -L "${lv_size}" -n "${lv_name}" "${vg_name}" && log "LV created: /dev/${vg_name}/${lv_name}"

    log "Formatting LV with ext4..."
    mkfs.ext4 "/dev/${vg_name}/${lv_name}"

    if [[ -n "${mount_point}" ]]; then
        mkdir -p "${mount_point}"
        echo "/dev/${vg_name}/${lv_name} ${mount_point} ext4 defaults 0 2" >> /etc/fstab
        mount "${mount_point}" && log "Mounted at ${mount_point}"
    fi

    log "✅ LVM stack created successfully."
    show_status
}

# ─── Snapshot ────────────────────────────────────────────────────────────────
create_snapshot() {
    local lv_name="$1"
    local vg_name="$2"
    local snap_name="$3"
    local snap_size="$4"

    log "Creating snapshot ${snap_name} of /dev/${vg_name}/${lv_name} (size: ${snap_size})"
    lvdisplay "/dev/${vg_name}/${lv_name}" &>/dev/null || \
        error "Source LV /dev/${vg_name}/${lv_name} does not exist."

    lvcreate -L "${snap_size}" -s -n "${snap_name}" "/dev/${vg_name}/${lv_name}"
    log "✅ Snapshot created: /dev/${vg_name}/${snap_name}"
}

# ─── Usage ───────────────────────────────────────────────────────────────────
usage() {
    cat <<EOF
Usage:
  sudo bash lvm_manager.sh --status
  sudo bash lvm_manager.sh --extend <disk_or_-> <vg_name> <lv_name> <size>
      Example: --extend /dev/sdb vg_data lv_data +10G
      Example: --extend - vg_data lv_data +100%FREE   (no new disk, just expand from free VG space)
  sudo bash lvm_manager.sh --create <disk> <vg_name> <lv_name> <size> [mount_point]
      Example: --create /dev/sdc vg_new lv_data 20G /mnt/data
  sudo bash lvm_manager.sh --snapshot <lv_name> <vg_name> <snap_name> <size>
      Example: --snapshot lv_data vg_data snap_backup 5G
EOF
    exit 1
}

# ─── Main ────────────────────────────────────────────────────────────────────
main() {
    check_root
    check_deps
    ensure_log_dir

    [[ $# -eq 0 ]] && usage

    case "$1" in
        --status)
            show_status
            ;;
        --extend)
            [[ $# -lt 5 ]] && usage
            extend_lv "$2" "$3" "$4" "$5"
            ;;
        --create)
            [[ $# -lt 5 ]] && usage
            create_lv "$2" "$3" "$4" "$5" "${6:-}"
            ;;
        --snapshot)
            [[ $# -lt 5 ]] && usage
            create_snapshot "$2" "$3" "$4" "$5"
            ;;
        *)
            usage
            ;;
    esac
}

main "$@"
