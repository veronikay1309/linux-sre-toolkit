# Runbook: Nginx Proxy Config Rollout

**Last Updated:** 2026-07-01  
**Owner:** SRE - System Delivery Team

---

## 1. Pre-Rollout Checklist

```bash
# Validate config on target proxy
sudo nginx -t

# Check current Nginx status
sudo systemctl status nginx

# Confirm current config backup exists
ls -lh /var/backup/nginx/
```

---

## 2. Rollout via Ansible (Preferred for Production)

```bash
# Dry run first
ansible-playbook ansible/playbooks/nginx_config.yml \
  -i ansible/inventory/hosts.ini \
  --check --diff

# Apply to production (one host at a time due to serial: 1)
ansible-playbook ansible/playbooks/nginx_config.yml \
  -i ansible/inventory/hosts.ini
```

---

## 3. Manual Rollout via Script

```bash
# Validate, backup, deploy, and reload in one command
sudo bash scripts/bash/nginx_rollout.sh --config /path/to/new/nginx.conf
```

---

## 4. Verify After Rollout

```bash
# Check Nginx is active
sudo systemctl status nginx

# Test HTTP response
curl -I http://localhost/health

# Check for 5xx errors in access log
sudo tail -100 /var/log/nginx/access.log | grep ' 5[0-9][0-9] '

# Test upstream connectivity
curl -v http://localhost/api/health
```

---

## 5. Rollback

**Automatic rollback** is triggered if `nginx -t` fails after deployment.

**Manual rollback:**
```bash
sudo bash scripts/bash/nginx_rollout.sh --rollback
```

This restores the latest backup from `/var/backup/nginx/`.

---

## 6. Common Errors

| Error | Cause | Fix |
|---|---|---|
| `nginx: [emerg] bind() to 0.0.0.0:443 failed` | Port in use | `lsof -i :443` to find process |
| `no "ssl_certificate" is defined` | Missing TLS cert | Check `ssl_certificate` path |
| `upstream ... failed` | Backend down | Check app service health |
| `worker_connections ... exceed open file limit` | Low ulimit | Increase `fs.file-max` |
