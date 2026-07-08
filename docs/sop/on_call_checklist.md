# On-Call SRE Checklist

**Purpose:** Standard Operating Procedure for on-call shift handover and incident response.  
**Owner:** SRE - System Delivery Team

---

## Shift Start Checklist

### 1. Infrastructure Health Check (First 15 Minutes)
```bash
# Run full distributed system health check
python3 /opt/sre/scripts/python/distributed_health.py --all

# Check all critical services on all hosts
ansible all -i ansible/inventory/hosts.ini -m shell \
  -a "systemctl is-active nginx mariadb rabbitmq-server elasticsearch aerospike 2>/dev/null || true"

# Check disk space across fleet
ansible all -i ansible/inventory/hosts.ini -m shell \
  -a "df -h / | awk 'NR==2'"
```

### 2. Review Active Alerts
- Check PagerDuty / OpsGenie for any open incidents
- Review Prometheus/Grafana dashboards
- Check `/var/log/sre/watchdog.log` for any recent service restarts

### 3. Review Previous Shift Handover Notes
- Read the handover document in Confluence/Notion
- Note any ongoing maintenance windows or known issues

---

## Incident Response Protocol

### Severity Levels

| Severity | Definition | Response Time | Example |
|---|---|---|---|
| P1 | Total outage — user-facing services down | < 5 min | Nginx down, Galera cluster split |
| P2 | Partial degradation — some users affected | < 15 min | One Galera node down, high disk |
| P3 | Non-critical issue — monitoring alert | < 1 hour | TLS cert < 30 days |
| P4 | Informational | Next business day | Log rotation failure |

### P1/P2 Response Steps

1. **Acknowledge** the alert in PagerDuty
2. **Assess** — Run `distributed_health.py --all` to get current state
3. **Communicate** — Post to `#sre-incidents` Slack channel: "Investigating P1: [description]"
4. **Follow SOP/Runbook** — Use appropriate runbook from `docs/runbooks/`
5. **Escalate** if unresolved in 20 minutes
6. **Resolve & Document** — Post resolution summary

---

## Quick Reference Commands

```bash
# Check all services across fleet
ansible all -m shell -a "systemctl is-active sshd nginx mariadb" -i ansible/inventory/hosts.ini

# Galera cluster status
mysql -u sre_admin -p -e "SHOW STATUS LIKE 'wsrep_cluster%';"

# Nginx reload (graceful)
sudo systemctl reload nginx

# View Nginx error log (last 50 lines)
sudo tail -50 /var/log/nginx/error.log

# Kill stuck DB connections (> 300 seconds)
mysql -u sre_admin -p -e "
  SELECT id, user, host, db, time, state, info
  FROM information_schema.processlist
  WHERE time > 300 AND command != 'Sleep';"

# RabbitMQ queue status
sudo rabbitmqctl list_queues name messages consumers

# Elasticsearch cluster health
curl -s http://localhost:9200/_cluster/health?pretty

# Check system load
uptime && free -h && df -h
```

---

## Escalation Matrix

| Issue | Escalate To |
|---|---|
| Galera cluster split-brain | Senior SRE / DB Lead |
| Data loss concern | DB Lead + Engineering Manager |
| Security incident | Security Team + VP Engineering |
| Hardware failure | Data Center / Cloud Provider |

---

## Shift End Checklist

- [ ] All P1/P2 incidents resolved or handed over
- [ ] Watchdog logs reviewed — no unexplained restarts
- [ ] Disk usage < 80% on all hosts
- [ ] Galera cluster: 3/3 nodes Synced
- [ ] Handover notes written and shared in `#sre-handover`
- [ ] Any pending OS patches documented
