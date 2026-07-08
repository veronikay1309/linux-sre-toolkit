# Architecture — linux-sre-toolkit

## Overview

`linux-sre-toolkit` is a production-grade SRE automation framework for managing
distributed infrastructure at scale. It provides a unified toolkit for Linux system
administration, configuration management, health monitoring, and incident response.

---

## System Architecture

```
┌─────────────────────────────────────────────────────────────────────────┐
│                         SRE Control Plane                               │
│                                                                         │
│  ┌─────────────┐   ┌──────────────┐   ┌────────────────────────────┐  │
│  │   Ansible   │   │ Bash Scripts │   │     Python Scripts          │  │
│  │  Playbooks  │   │  (sysadmin)  │   │   (health monitoring)       │  │
│  └──────┬──────┘   └──────┬───────┘   └──────────────┬─────────────┘  │
│         │                 │                          │                  │
└─────────┼─────────────────┼──────────────────────────┼─────────────────┘
          │                 │                          │
          ▼                 ▼                          ▼
┌─────────────────────────────────────────────────────────────────────────┐
│                       Production Infrastructure                         │
│                                                                         │
│  ┌──────────────┐   ┌──────────────┐   ┌──────────────────────────┐   │
│  │  Nginx Proxy │   │    Galera    │   │    Message & Cache Layer  │   │
│  │  (proxy01,   │   │   Cluster   │   │  ┌──────────┐ ┌────────┐  │   │
│  │   proxy02)   │   │ (db01-db03) │   │  │ RabbitMQ │ │ Aerospike│  │   │
│  └──────┬───────┘   └──────┬───────┘   │  └──────────┘ └────────┘  │   │
│         │                 │            │  ┌──────────────────────┐   │   │
│         │                 │            │  │    Elasticsearch     │   │   │
│         │                 │            │  └──────────────────────┘   │   │
│         │                 │            └──────────────────────────────┘   │
│         ▼                 ▼                                              │
│  ┌──────────────────────────────────────────────────────────────────┐  │
│  │              Application Servers (web01, web02)                  │  │
│  └──────────────────────────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────────────────┘
          │
          ▼
┌────────────────────────────────────────────────────────┐
│                 Monitoring & Alerting                   │
│   Prometheus → Alert Rules → PagerDuty / Slack / Email │
└────────────────────────────────────────────────────────┘
```

---

## Component Map

| Component | Technology | Purpose |
|---|---|---|
| Reverse Proxy | Nginx 1.25 | TLS termination, load balancing, rate limiting |
| Database Cluster | MariaDB 10.11 + Galera 4 | Multi-master SQL with synchronous replication |
| Message Broker | RabbitMQ 3.13 | Async task queues, event streaming |
| In-Memory Store | Aerospike 7 | Low-latency KV store for session/cache |
| Search Engine | Elasticsearch 8 | Full-text search, log aggregation |
| IaC | Ansible 2.12+ | OS patching, config deployment, DB maintenance |
| Scripting | Bash, Python 3 | Automation, health checks, monitoring |
| Containerization | Docker + Compose | Local development & test environment |
| Monitoring | Prometheus + Alertmanager | Metrics collection and alerting |

---

## Network Topology

```
Management Network (192.168.0.0/24) — SSH, Ansible
    └── All hosts

Internal Network (192.168.1.0/24)
    ├── proxy01: 192.168.1.30  (Nginx)
    ├── proxy02: 192.168.1.31  (Nginx)
    ├── web01:   192.168.1.10  (App servers)
    ├── web02:   192.168.1.11
    ├── db01:    192.168.1.20  (Galera node 1)
    ├── db02:    192.168.1.21  (Galera node 2)
    └── db03:    192.168.1.22  (Galera node 3)

Port Matrix:
    22    — SSH (management only)
    80    — HTTP (redirects to 443)
    443   — HTTPS
    3306  — MariaDB (internal only)
    4567  — Galera cluster communication
    4568  — Galera IST
    4444  — Galera SST
    5672  — RabbitMQ AMQP
    15672 — RabbitMQ Management UI (internal)
    9200  — Elasticsearch HTTP
    9300  — Elasticsearch transport
    3000  — Aerospike service
```

---

## Security Model

- All external traffic terminates at Nginx (TLS 1.2/1.3 only)
- Internal services bind only to internal network interfaces
- Firewall: iptables DROP policy — allow-list only
- Database access restricted to internal CIDR (192.168.1.0/24)
- Ansible uses SSH key-based auth (no password auth)
- Secrets managed via Ansible Vault
