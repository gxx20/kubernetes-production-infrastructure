# Kubernetes Production Infrastructure

![Kubernetes](https://img.shields.io/badge/Kubernetes-326CE5?logo=kubernetes&logoColor=white)
![Docker](https://img.shields.io/badge/Docker-2496ED?logo=docker&logoColor=white)
![Helm](https://img.shields.io/badge/Helm-0F1689?logo=helm&logoColor=white)
![Argo CD](https://img.shields.io/badge/Argo_CD-EF7B4D?logo=argo&logoColor=white)
![Prometheus](https://img.shields.io/badge/Prometheus-E6522C?logo=prometheus&logoColor=white)
![Grafana](https://img.shields.io/badge/Grafana-F46800?logo=grafana&logoColor=white)
![Infrastructure CI](https://github.com/gxx20/kubernetes-production-infrastructure/actions/workflows/infrastructure-ci.yaml/badge.svg)

## Overview

A personal Master's-level project in infrastructure engineering. It covers the design, deployment, security and operation of a production-oriented Kubernetes laboratory.

The work starts with cluster deployment and network isolation, then covers observability, autoscaling, GitOps delivery and disaster recovery.

The infrastructure runs locally using Kind and Docker Desktop, without requiring paid cloud resources.

## Architecture

```mermaid
flowchart TD
    DEV[Infrastructure Administrator]
    GIT[GitHub Repository]
    CI[GitHub Actions]
    ARGO[Argo CD]
    LB[LoadBalancer]
    GW[Traefik Gateway API]

    subgraph PROD["Production Lab - Kubernetes"]
        CP[Control Plane]
        W1[Worker Node 1]
        W2[Worker Node 2]

        NGINX[Nginx Replicas]
        STORAGE[Persistent Storage]
        HPA[Horizontal Pod Autoscaler]
        METRICS[Metrics Server]
        VALIDATION[GitOps Validation Workload]

        PROM[Prometheus]
        GRAF[Grafana]
        ALERT[Alertmanager]
        ALLOY[Grafana Alloy]
        LOKI[Loki]

        CP --> W1
        CP --> W2
        W1 --> NGINX
        W2 --> NGINX
        NGINX --> HPA
        METRICS --> HPA
        PROM --> GRAF
        PROM --> ALERT
        ALLOY --> LOKI
        LOKI --> GRAF
        NGINX -. Metrics .-> PROM
        NGINX -. Logs .-> ALLOY
    end

    subgraph LAB["Isolated Encryption Lab"]
        ETCD[etcd]
        ENC[Secrets Encryption]
        BACKUP[Local Snapshot Backup]
        ETCD --> BACKUP
        ENC --> ETCD
    end

    DEV --> GIT
    GIT --> CI
    GIT --> ARGO
    ARGO --> VALIDATION
    LB --> GW
    GW --> NGINX
    DEV --> LAB
```

The main cluster contains one control-plane node and two worker nodes.

A separate Kubernetes cluster is dedicated to Secrets encryption and disaster recovery experiments.

## Core Features

| Domain | Implementation |
|---|---|
| Infrastructure | Multi-node Kubernetes cluster |
| Resilience | Replicated workloads and automatic Pod recovery |
| Networking | Traefik, Gateway API and LoadBalancer |
| Storage | PersistentVolumes, PersistentVolumeClaims and StatefulSets |
| Configuration | Helm and Kustomize |
| Identity | ServiceAccounts and restricted RBAC |
| Security | NetworkPolicies, Pod Security Admission and container hardening |
| Encryption | Secrets encryption at rest and key rotation |
| Deployment | Rolling updates and rollback |
| Monitoring | Prometheus, Grafana and Blackbox Exporter |
| Alerting | Alertmanager and a custom webhook receiver |
| Logging | Loki and Grafana Alloy |
| Autoscaling | Metrics Server and Horizontal Pod Autoscaler |
| GitOps | Argo CD, automated synchronization, self-healing and pruning |
| CI/CD | GitHub Actions and GitOps delivery |
| Disaster Recovery | etcd snapshot backup and restoration |

## Technology Stack

| Category | Technologies |
|---|---|
| Container orchestration | Kubernetes, Kind, Docker |
| Networking | Traefik, Gateway API, Kubernetes NetworkPolicies |
| Infrastructure configuration | YAML, Helm, Kustomize |
| Observability | Prometheus, Grafana, Alertmanager, Blackbox Exporter |
| Centralized logging | Loki, Alloy |
| Automation | Python, Bash |
| Delivery | Git, GitHub Actions, Argo CD |
| Security | TLS, RBAC, Gitleaks, GPG |
| Disaster recovery | etcdctl, etcdutl |

## Security Architecture

Security controls operate at the network, identity and container levels:

- Namespace isolation and default-deny NetworkPolicies.
- Dedicated ServiceAccounts and least-privilege RBAC.
- Restricted Pod Security Admission for application workloads.
- Non-root containers and read-only root filesystems.
- Disabled privilege escalation and dropped Linux capabilities.
- RuntimeDefault seccomp profiles.
- TLS verification for Metrics Server and Kubelet communication.
- Secrets encryption and key rotation in the isolated lab.
- Restricted Argo CD projects and repository permissions.
- Read-only GitHub SSH deploy key.
- Automated secret detection with Gitleaks.

Authorization tests covered both permitted and denied operations. Network connectivity tests and runtime checks assessed the other security controls.

## Experimental Results

| Validation | Result |
|---|---|
| Main cluster nodes | 3/3 Ready |
| Nominal Prometheus targets | 38/38 UP |
| Observability validation | 14/14 passed |
| Centralized logging validation | 20/20 passed |
| Autoscaling validation | 43/43 passed |
| GitOps validation | 61/61 passed |
| Cumulative regression checks | 138/138 passed |
| Custom Grafana dashboards | 5 |
| Production Nginx scaling | 3 to 6 replicas |
| GitOps Nginx scaling | 2 to 4 replicas |
| GitOps load-test requests | 3,632,762 successful requests |
| GitOps rollback | Validated |
| Secrets encryption key rotation | Validated |
| etcd snapshot restoration | Validated |
| Encrypted Secret recovery | Validated |
| GitHub Actions pipeline | Passed |

The HTTP load-test results were obtained in a local laboratory environment and are not intended as production capacity benchmarks.

## Monitoring and Observability

Five custom Grafana dashboards provide visibility into:

1. Kubernetes infrastructure health.
2. Application availability and performance.
3. Centralized logging.
4. Horizontal Pod Autoscaler behavior.
5. GitOps infrastructure health.

Prometheus collects infrastructure and application metrics. Alertmanager processes application alerts, while Loki and Alloy provide centralized log collection for selected namespaces.

## GitOps and CI/CD

GitHub Actions performs automated infrastructure validation, including YAML and JSON parsing, Python checks, Bash syntax validation, Helm linting, Kustomize rendering and secret detection.

Argo CD independently reconciles an isolated validation application using Git as its source of truth.

The GitOps tests covered the following operations:

- Automated synchronization.
- Configuration drift correction.
- Resource pruning.
- Git-based updates and rollback.
- Coexistence with Horizontal Pod Autoscaler management.

GitHub Actions does not require direct access to the Kubernetes cluster.

## Disaster Recovery

The disaster recovery experiment in the isolated cluster covered:

- Authenticated etcd snapshot creation.
- SHA-256 integrity verification.
- Encrypted backup of the encryption provider configuration.
- Snapshot restoration with revision bumping.
- Recovery of a deleted ConfigMap.
- Recovery and decryption of a deleted Secret.

The main laboratory had three Ready nodes and passed all 61 GitOps regression checks after the experiment.

## Repository Structure

| Directory | Purpose |
|---|---|
| .github/workflows/ | Continuous integration |
| cluster/ | Kubernetes cluster configuration |
| manifests/ | Application and storage resources |
| security/ | Security policies and validation resources |
| charts/ | Custom Helm charts |
| monitoring/ | Metrics, dashboards and alerting |
| logging/ | Centralized logging |
| autoscaling/ | Metrics Server and HPA |
| gitops/ | Argo CD and GitOps configuration |
| scripts/ | Installation and validation automation |
| docs/ | Technical documentation |

## Documentation

### Infrastructure

- [Network infrastructure](docs/network-infrastructure.md)
- [Storage infrastructure](docs/storage-infrastructure.md)
- [Helm infrastructure](docs/helm-infrastructure.md)
- [Fresh cluster validation](docs/fresh-cluster-validation.md)

### Security

- [Identity and RBAC](docs/identity-and-rbac.md)
- [Network policies](docs/network-policies.md)
- [Container security](docs/security-context.md)
- [Pod Security Admission](docs/pod-security-admission.md)
- [Secrets encryption](docs/secrets-encryption.md)
- [Security audit](docs/security-audit.md)

### Operations and Delivery

- [Observability](docs/observability-infrastructure.md)
- [Centralized logging](docs/logging-infrastructure.md)
- [Autoscaling](docs/autoscaling-infrastructure.md)
- [GitOps](docs/gitops-infrastructure.md)
- [CI/CD](docs/ci-cd-infrastructure.md)
- [Disaster recovery](docs/disaster-recovery.md)

## Local Validation

Static infrastructure checks can be executed with:

```bash
bash scripts/validate-ci.sh
```

After deploying the corresponding infrastructure components, the operational validation scripts can be executed:

```bash
python3 scripts/test-observability.py
python3 scripts/test-logging.py
python3 scripts/test-autoscaling.py
python3 scripts/test-gitops.py
```

Operational tests require the configured Kind clusters, Python dependencies and any necessary local port-forwards.

Installation procedures and prerequisites are described in the corresponding technical documentation.

## Limitations

This project is a production-oriented academic laboratory, not an infrastructure certified for production use.

Its main limitations include:

- A single control-plane node in each cluster.
- Local storage without distributed storage redundancy.
- Single-replica GitOps and logging components.
- Local backups without off-site disaster protection.
- Secrets encryption experiments limited to the isolated lab.
- Static CI checks without full remote integration testing.
- GitOps synchronization not gated by CI completion.
- No production service-level agreement.

## Author

**Xuxin GUO**

Master's student in Computer Science

Network and Systems Engineering (IRS)

Université Paris-Saclay

Personal project focused on Cloud Infrastructure, Kubernetes, DevOps, Network Engineering and Security.
