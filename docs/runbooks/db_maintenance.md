# Runbook: MariaDB / Galera Database Maintenance

**Last Updated:** 2026-07-01  
**Owner:** SRE - System Delivery Team

---

## 1. Routine Maintenance Checklist

Run via Ansible (preferred):
```bash
ansible-playbook ansible/playbooks/db_maintenance.yml -i ansible/inventory/hosts.ini
```

Or manually per node:

### a. Check Galera Cluster Health

```bash
# Must show: wsrep_cluster_size >= 3, wsrep_local_state_comment = Synced
mysql -u sre_admin -p -e "SHOW STATUS LIKE 'wsrep%';"
```

### b. Analyze Tables (Fix Statistics)

```bash
mysql -u sre_admin -p -e "
  SELECT CONCAT('ANALYZE TABLE ', table_schema, '.', table_name, ';')
  FROM information_schema.tables
  WHERE table_schema NOT IN ('mysql','information_schema','performance_schema','sys')
  AND engine='InnoDB';" -s -r | mysql -u sre_admin -p
```

### c. Purge Old Binary Logs

```bash
# Purge logs older than 7 days
mysql -u sre_admin -p -e "PURGE BINARY LOGS BEFORE DATE_SUB(NOW(), INTERVAL 7 DAY);"

# Show current binary log files
mysql -u sre_admin -p -e "SHOW BINARY LOGS;"
```

### d. Identify Fragmented Tables

```bash
python3 scripts/python/db_shard_manager.py --fragmented --threshold 50
```

### e. Optimize Fragmented Tables

```bash
# Use ALTER TABLE (online in InnoDB, minimal locking)
mysql -u sre_admin -p -e "ALTER TABLE mydb.events ENGINE=InnoDB;"
```

---

## 2. Shard & Partition Operations

### List All Partitions

```bash
python3 scripts/python/db_shard_manager.py --partitions
```

### Add a New Partition

```sql
ALTER TABLE mydb.events
ADD PARTITION (PARTITION p2024_q3 VALUES LESS THAN (UNIX_TIMESTAMP('2024-10-01')));
```

### Drop Old Partition (Faster Than DELETE)

```sql
-- ⚠ This PERMANENTLY deletes partition data!
ALTER TABLE mydb.events DROP PARTITION p2022_q1;
```

---

## 3. Controlled Table Truncation

> **CAUTION:** Truncation is non-reversible. Always backup first.

**Dry-run (safe preview):**
```bash
python3 scripts/python/db_shard_manager.py --truncate mydb.old_events --dry-run
```

**Live execution:**
```bash
python3 scripts/python/db_shard_manager.py --truncate mydb.old_events --no-dry-run
```

---

## 4. Emergency: Galera Node Re-Join

If a node falls out of the cluster:

```bash
# Stop MariaDB on the lagging node
sudo systemctl stop mariadb

# Check Galera state on ALL nodes (find the most advanced)
mysql -u sre_admin -p -e "SHOW STATUS LIKE 'wsrep_last_committed';"

# On the lagging node — clear grastate to force SST
echo -e "pc.bootstrap=No\nseqno: -1" > /var/lib/mysql/grastate.dat

# Restart MariaDB — it will SST from a healthy node
sudo systemctl start mariadb
```
