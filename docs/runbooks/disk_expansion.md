# Runbook: Disk Expansion via LVM

**Last Updated:** 2026-07-01  
**Owner:** SRE - System Delivery Team  
**Severity:** P2 (Service Degraded) → P1 if disk is full

---

## 1. Trigger Conditions

This runbook is triggered when:
- `DiskSpaceWarning` alert fires (< 20% free)
- `DiskSpaceCritical` alert fires (< 10% free)
- Manual request for disk expansion

---

## 2. Pre-Checks (Do First!)

```bash
# 1. Confirm disk usage
df -hT

# 2. Check if LVM is in use
lsblk -o NAME,TYPE,SIZE,FSTYPE,MOUNTPOINT

# 3. Check VG free space
vgs --units g

# 4. Check available LV space
lvs --units g
```

If **VG has free space** → skip to Step 4 (extend LV directly).  
If **VG has NO free space** → start from Step 3 (add new disk).

---

## 3. Add New Physical Disk to Volume Group

> Only if VG has insufficient free space.

```bash
# List available block devices
lsblk

# Prepare the new disk as a PV (WARNING: this wipes the disk)
sudo pvcreate /dev/sdb

# Extend the VG with the new PV
sudo vgextend vg_data /dev/sdb

# Confirm VG now has free space
vgs
```

Or use the script:
```bash
sudo bash scripts/bash/lvm_manager.sh --extend /dev/sdb vg_data lv_data +10G
```

---

## 4. Extend the Logical Volume

```bash
# Extend by fixed size
sudo lvextend -L +10G /dev/vg_data/lv_data

# Extend to use all free space
sudo lvextend -l +100%FREE /dev/vg_data/lv_data
```

---

## 5. Resize the Filesystem

**For ext4:**
```bash
sudo resize2fs /dev/vg_data/lv_data
```

**For XFS (must be mounted):**
```bash
sudo xfs_growfs /mount/point
```

---

## 6. Verify

```bash
df -hT
lvs --units g
```

---

## 7. Rollback (if resize fails)

LVM extension is **non-destructive** — data is not affected by extending an LV.  
If the filesystem resize fails:
1. Do **not** reduce the LV (this can cause data loss)
2. Check filesystem integrity: `fsck -n /dev/vg_data/lv_data`
3. Escalate to senior SRE if filesystem is corrupted

---

## 8. Post-Action

- Update capacity planning spreadsheet
- Close alert in PagerDuty
- Add to weekly infra report
