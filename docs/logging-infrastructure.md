# Kubernetes Centralized Logging Infrastructure

## 1. Overview

The centralized logging infrastructure extends the existing
Kubernetes monitoring platform with automated log collection,
persistent storage, LogQL queries and alert correlation.

The implementation uses Grafana Alloy, Grafana Loki and the
existing Grafana deployment.

## 2. Architecture

```mermaid
flowchart TD
    P[Production Pods] --> API[Kubernetes API]
    H[Helm Validation Pods] --> API
    T[Traefik Pods] --> API
    M[Monitoring Pods] --> API

    API --> A[Grafana Alloy]
    A --> L[Grafana Loki]
    L --> V[Persistent Volume]
    L --> G[Grafana]

    PR[Prometheus] --> AM[Alertmanager]
    AM --> W[Alert Webhook]
    W --> API
    PR --> G
```

Alloy discovers Kubernetes workloads and collects container
logs through the Kubernetes API. Logs are forwarded to Loki
and queried through Grafana.

## 3. Component Versions

| Component | Chart version | Application version |
|-----------|---------------|---------------------|
| Grafana Loki | 22.1.1 | 3.7.11 |
| Grafana Alloy | 1.17.0 | v1.23.0 |
| Kubernetes | - | v1.37.0 |

Container images are pinned using multi-architecture SHA256
digests. ARM64 execution was validated on the local KIND cluster.

## 4. Loki Deployment

Loki runs in monolithic mode with one replica.

The deployment includes:

- TSDB index storage using schema v13.
- Filesystem-based chunk storage.
- Replication factor of one.
- A 5 GiB persistent volume claim.
- Seven-day log retention.
- Write-Ahead Log recovery.
- Internal ClusterIP services.
- Disabled external caches, gateway and canary.

This architecture is designed for a resource-constrained
Kubernetes laboratory rather than a highly available
production logging platform.

## 5. Alloy Deployment

Alloy runs as a single-replica Deployment.

Its configuration uses the following components:

- discovery.kubernetes
- discovery.relabel
- loki.source.kubernetes
- loki.write

The collector reads logs directly through the Kubernetes API,
without mounting host filesystems or container runtime sockets.

The Recreate deployment strategy avoids overlapping collectors
during updates but introduces a temporary collection interruption.

The working directory uses an emptyDir volume.

## 6. Resource Configuration

| Component | CPU request | CPU limit | Memory request | Memory limit |
|-----------|-------------|-----------|----------------|--------------|
| Loki | 100m | 500m | 256Mi | 512Mi |
| Alloy | 50m | 250m | 128Mi | 256Mi |

Resource consumption was observed through existing Prometheus
container metrics.

One initial measurement after enabling collection recorded:

| Component | CPU | Working set memory |
|-----------|-----|--------------------|
| Loki | 8.738m | 120.527 MiB |
| Alloy | 4.660m | 73.754 MiB |

These measurements represent laboratory observations rather
than production capacity benchmarks.

## 7. Security Context

The logging namespace enforces the Restricted Pod Security
Standard.

Both workloads use:

- Non-root UID and GID 10001.
- RuntimeDefault seccomp profile.
- Disabled privilege escalation.
- Dropped Linux capabilities.
- Read-only root filesystems.
- Explicit resource requests and limits.

Runtime process inspections confirmed the configured identity,
capability restrictions, seccomp filtering and filesystem mounts.

Loki does not mount a Kubernetes ServiceAccount token.

Alloy uses a dedicated ServiceAccount with a projected,
read-only token required for Kubernetes API authentication.

## 8. Role-Based Access Control

Alloy is authorized to discover Pods and read container logs
in the following namespaces:

- production
- helm-validation
- traefik
- monitoring

Permissions are granted through namespaced Roles and
RoleBindings.

Alloy does not receive additional cluster-wide RBAC permissions.

Access to Secrets, ConfigMaps and Pod deletion is denied
by the tested authorization configuration.

Access to logs in secret-validation, kube-system and logging
is excluded.

All 34 RBAC authorization checks passed.

## 9. Network Isolation

The logging namespace uses a default-deny NetworkPolicy
for ingress and egress.

Loki accepts HTTP connections from Alloy and Grafana.

Additional rules allow DNS resolution and required internal
Loki gRPC and Memberlist communications.

Alloy is authorized to communicate with:

- CoreDNS on TCP and UDP port 53.
- Kubernetes API service and ready endpoints.
- Loki on TCP port 3100.

The installer dynamically discovers Kubernetes API addresses.

Runtime network validation confirmed:

| Connection | Expected result | Observed result |
|------------|-----------------|-----------------|
| Grafana to Loki | Allowed | HTTP 200 |
| Unauthorized client to Loki | Denied | Timeout |
| Alloy to Loki | Allowed | HTTP 200 |
| Alloy to Prometheus | Denied | Timeout |
| Alloy to Grafana | Denied | Timeout |

These tests validate the selected network paths rather than
every possible traffic path.

## 10. Log Collection and Labels

The collector attaches Kubernetes metadata to log streams,
including:

- cluster
- namespace
- pod
- container
- node
- job

Logs were successfully retrieved from all four authorized
namespaces.

High-cardinality alert identifiers are retained in log content
rather than explicitly configured as indexed stream labels.

## 11. Persistence and WAL Recovery

A unique validation log was inserted through the Loki API.

The Loki Pod was deleted and recreated while preserving
its PersistentVolumeClaim.

The original log and timestamp were recovered successfully.

The PVC UID and persistent volume remained unchanged.

The WAL recovery completed without reported errors in
approximately 53.44 milliseconds.

This validates persistence following normal Pod recreation,
not recovery from permanent node loss or abrupt storage failure.

## 12. Retention and Storage Audit

Loki uses a seven-day retention policy.

| Parameter | Value |
|-----------|-------|
| Retention period | 168 hours |
| Compaction interval | 10 minutes |
| Retention application interval | 15 minutes |
| Retention deletion delay | 2 hours |
| Deletion workers | 10 |
| Delete request store | filesystem |

The runtime configuration confirmed that retention was enabled.

The Compactor reached the ACTIVE state and completed eight
successful retention operations during the observed test period.

The last reported retention operation took approximately
131.89 milliseconds.

No pending deletion requests were observed.

The Loki working directory occupied approximately 1.9 MiB
during the storage audit.

Actual expiration and physical deletion of seven-day-old
logs have not yet been observed.

The local-path provisioner does not necessarily enforce the
requested PVC capacity as a filesystem quota.

## 13. Grafana Integration

The Loki datasource is provisioned automatically through
a Kubernetes ConfigMap.

Its configuration uses the internal Loki service and
does not replace Prometheus as the default datasource.

The centralized logging dashboard is provisioned using
Kustomize and the existing Grafana dashboard sidecar.

Dashboard UID: irs-centralized-logging

The dashboard contains twelve panels combining LogQL
and PromQL queries.

All twelve panel queries passed API validation.

Eleven panels returned data during validation. The webhook
notification panel was initially empty because no matching
recent notification was available.

Dashboard layout validation confirmed twelve unique panel
identifiers and no overlapping panels.

## 14. LogQL Validation

Example queries:

### Production application logs

```logql
{namespace="production", container="nginx"}
```

### Logs per namespace

```logql
sum by (namespace) (
  count_over_time({job="kubernetes-pods"}[1m])
)
```

### HTTP error logs

```logql
{namespace="production", container="nginx"}
|~ "\" [45][0-9]{2} "
```

Five intentional HTTP 404 responses were generated and
all five were retrieved successfully through Grafana.

Live log streaming and per-Pod log aggregation were
also validated.

## 15. End-to-End Alert Correlation

A temporary synthetic Prometheus alert was created to
validate the complete observability pipeline.

```mermaid
flowchart LR
    P[Prometheus] --> A[Alertmanager]
    A --> W[Webhook]
    W --> C[Alloy]
    C --> L[Loki]
    L --> G[Grafana]
```

Both firing and resolved notifications were collected and
displayed through Grafana.

The notifications shared the same alert fingerprint,
confirming their correlation.

| Event | Observed notification delay |
|-------|-----------------------------|
| Firing | 10.028 seconds |
| Resolved | 25.038 seconds |

The delays measure notification delivery to the webhook,
not complete ingestion or visualization latency.

The temporary PrometheusRule was removed after validation.

## 16. Automated Installation

The logging infrastructure can be installed using:

```bash
source .venv/bin/activate
./scripts/install-logging.sh
```

The installer validates dependencies, prepares Helm
repositories, applies security manifests, discovers Kubernetes
API endpoints, deploys Loki and Alloy, and provisions Grafana
resources.

Re-execution upgraded both Helm releases to revision two
without replacing either Pod or the persistent volume.

No container restarts were observed during this test.

## 17. Automated Validation

Start the local Loki port-forward:

```bash
kubectl --context kind-production-lab \
  -n logging port-forward \
  --address 127.0.0.1 \
  pod/loki-0 3100:3100
```

Run the logging validation script:

```bash
./scripts/test-logging.py
```

Run the existing observability validation:

```bash
./scripts/test-observability.py
```

Validation results:

| Test category | Result |
|---------------|--------|
| Alloy RBAC checks | 34/34 |
| Namespace log collection | 4/4 |
| Dashboard query validation | 12/12 |
| Automated logging validation | 20/20 |
| Observability regression tests | 14/14 |

The existing 35 Prometheus scrape targets remained healthy.

## 18. Limitations and Future Improvements

The logging infrastructure has the following limitations:

- Loki and Alloy use single replicas.
- Local storage is not replicated across Kubernetes nodes.
- Loki uses internal HTTP without application authentication.
- NetworkPolicies do not distinguish HTTP read and write operations.
- Alloy uses temporary storage for its working directory.
- Collector recreation may result in log replay or collection gaps.
- Logs from all authorized containers may contain sensitive content.
- Effective seven-day log expiration has not been demonstrated.
- Fresh-cluster installation remains to be validated.
- Dedicated Loki and Alloy metric scraping is not yet configured.
- The automated validation requires a local Loki port-forward.
- Automated checks do not repeat every active network security test.
- Clock synchronization warnings may occur in the local KIND environment.

A production deployment would require stronger authentication,
encrypted transport, replicated storage, capacity planning,
log redaction, comprehensive monitoring and tested disaster
recovery procedures.

## 19. Conclusion

The centralized logging infrastructure provides a reproducible
and security-oriented foundation for collecting, storing and
analyzing Kubernetes application logs.

The integration of metrics, alerts and logs improves
troubleshooting capabilities and prepares the platform for
future autoscaling and GitOps implementation.
