# linux-sre-toolkit 🛠️

> A production-grade Linux SRE toolkit for managing, automating, and monitoring distributed infrastructure at scale.
> Designed to reflect real-world responsibilities of an SRE - System Delivery team at a high-throughput FinTech platform.

---

## 📌 Overview

This toolkit consolidates automation, configuration management, and health-monitoring scripts for the following distributed systems:

- **Galera Cluster** (MariaDB multi-master replication)
- **Nginx** (Reverse proxy / load balancer)
- **Elasticsearch** (Search & log aggregation)
- **RabbitMQ (RMQ)** (Message broker)
- **Aerospike** (In-memory NoSQL database)

---

## 🗂️ Project Structure

```
linux-sre-toolkit/
├── ansible/              # Infrastructure as Code — Ansible playbooks & roles
│   ├── inventory/        # Host inventory definitions
│   ├── playbooks/        # OS patching, Nginx rollout, DB maintenance
│   └── roles/            # Reusable roles: common, nginx, mariadb
├── scripts/
│   ├── bash/             # LVM, service watchdog, firewall, cron, patching
│   └── python/           # TLS checker, DNS health, DB shard manager, distributed health
├── nginx/                # Nginx config templates (Jinja2) + production sample
├── docker/               # Docker-based local test environment
├── cron/                 # Sample crontab entries for automation jobs
├── monitoring/           # Alert rules + Grafana dashboard definitions
├── docs/
│   ├── runbooks/         # Step-by-step operational runbooks
│   └── sop/              # Standard Operating Procedures (SOPs)
└── tests/                # Bash script unit tests
```

---

## 🚀 Quick Start

### Prerequisites

- Linux (Ubuntu 20.04+ / CentOS 7+ / RHEL 8+)
- Python 3.8+
- Ansible 2.12+
- Docker & Docker Compose
- `shellcheck` (for script linting)

### 1. Clone the Repository

```bash
git clone https://github.com/<your-username>/linux-sre-toolkit.git
cd linux-sre-toolkit
```

### 2. Spin Up Local Test Environment

```bash
cd docker
docker compose up -d
```

This starts:
- MariaDB Galera node (x1 for local)
- Nginx proxy
- Elasticsearch
- RabbitMQ
- Aerospike

### 3. Run Distributed System Health Checks

```bash
python3 scripts/python/distributed_health.py --all
```

### 4. Run Ansible OS Patching Playbook (dry-run)

```bash
ansible-playbook ansible/playbooks/os_patching.yml \
  -i ansible/inventory/hosts.ini \
  --check
```

### 5. LVM Management

```bash
sudo bash scripts/bash/lvm_manager.sh --status
sudo bash scripts/bash/lvm_manager.sh --extend /dev/sdb vg_data lv_data +10G
```

### 6. TLS Certificate Expiry Check

```bash
python3 scripts/python/tls_cert_checker.py --hosts hosts.txt --warn-days 30
```

---

## 📋 Key Features

| Feature | Script / Playbook |
|---|---|
| OS Vulnerability Patching | `ansible/playbooks/os_patching.yml`, `scripts/bash/os_patch.sh` |
| LVM Disk Expansion | `scripts/bash/lvm_manager.sh` |
| Service Auto-Restart Watchdog | `scripts/bash/service_watchdog.sh` |
| Nginx Proxy Rollout | `ansible/playbooks/nginx_config.yml`, `scripts/bash/nginx_rollout.sh` |
| Firewall Rule Management | `scripts/bash/firewall_rules.sh` |
| TLS Cert Expiry Monitoring | `scripts/python/tls_cert_checker.py` |
| DNS Health Check | `scripts/python/dns_health_check.py` |
| DB Shard Manager (MariaDB) | `scripts/python/db_shard_manager.py` |
| Distributed System Health | `scripts/python/distributed_health.py` |
| Cron Job Setup | `scripts/bash/cron_setup.sh`, `cron/crontab.example` |

---

## 📖 Runbooks

- [Disk Expansion](docs/runbooks/disk_expansion.md)
- [DB Maintenance](docs/runbooks/db_maintenance.md)
- [Nginx Config Rollout](docs/runbooks/nginx_rollout.md)
- [On-Call Checklist](docs/sop/on_call_checklist.md)

---

## 🧪 Testing

```bash
bash tests/test_scripts.sh
```

For Ansible playbook syntax check:

```bash
ansible-playbook ansible/playbooks/os_patching.yml --syntax-check
ansible-lint ansible/playbooks/
```

For Python scripts:

```bash
python3 -m pytest scripts/python/ -v
```

---

## 🛡️ Technologies Used

- **IaC**: Ansible 2.12+
- **Scripting**: Bash, Python 3
- **Databases**: MariaDB / Galera Cluster
- **Proxy**: Nginx
- **Messaging**: RabbitMQ
- **Search**: Elasticsearch 8.x
- **NoSQL**: Aerospike
- **Containers**: Docker, Docker Compose
- **Monitoring**: Prometheus-compatible alert rules, Grafana

---

## 📄 License

MIT License — free to use and adapt.
