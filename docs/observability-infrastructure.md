# Kubernetes Observability Infrastructure

## 1. Overview

The observability stack provides infrastructure monitoring,
application monitoring, HTTP availability checks, dashboards,
alert evaluation and webhook-based notifications.

The implementation targets a three-node Kubernetes lab
running on Kind and Docker Desktop.

## 2. Architecture

```mermaid
flowchart TD
    K[Kubernetes nodes and workloads] --> P[Prometheus]
    N[Nginx exporters] --> P
    T[Traefik metrics] --> P
    B[Blackbox Exporter] --> P
    P --> G[Grafana]
    P --> A[Alertmanager]
    A --> W[Alert Webhook Receiver]
    W --> L[Structured JSON logs]
```

## 3. Component versions

| Component | Version |
|---|---|
| Kubernetes | 1.37.0 |
| kube-prometheus-stack | 96.2.1 |
| Prometheus | 3.17.0 |
| Grafana | 13.4.0 |
| Alertmanager | 0.35.1 |
| Blackbox Exporter | 0.30.0 |
| Blackbox Helm chart | 12.1.1 |
| Nginx Prometheus Exporter image tag | 1.5.3 |
| Webhook Python runtime | 3.13.18 |

Helm chart versions are pinned. The custom exporter and
webhook images are referenced using immutable image digests.

## 4. Metrics collection

Prometheus collects infrastructure and application metrics
through ServiceMonitor, PodMonitor and Probe resources.

The validated configuration contains 35 active scrape targets:

| Component | Targets |
|---|---:|
| Kubelet | 9 |
| Node Exporter | 3 |
| CoreDNS | 2 |
| Prometheus | 2 |
| Alertmanager | 2 |
| Kubernetes API server | 1 |
| Grafana | 1 |
| Prometheus Operator | 1 |
| Kube State Metrics | 1 |
| Traefik | 2 |
| Nginx Helm deployment | 5 |
| Nginx production deployment | 3 |
| Blackbox Exporter | 1 |
| HTTP probes | 2 |
| Total | 35 |

Nginx metrics are collected through dedicated exporter
sidecars. The internal stub status endpoint is accessible
through the Pod loopback interface.

## 5. HTTP availability monitoring

Blackbox Exporter validates two application paths:

- Direct access through the production Nginx Service.
- Access through Traefik and the production Gateway route.

Both probes validate HTTP status 200 and the expected
response body.

A temporary HTTPRoute failure was introduced during
validation. The synthetic probe detected HTTP 404 and
returned to a successful state after route restoration.

The permanent production probes remained successful
during the observed validation window.

## 6. Grafana dashboards

Two custom dashboards are provisioned through ConfigMaps:

- Kubernetes Production Infrastructure Overview: 12 panels.
- Application Observability Overview: 18 panels.

The dashboards cover infrastructure health, CPU and memory
usage, workload availability, scrape health, HTTP requests,
error ratios, response duration and probe availability.

Both dashboard definitions are version-controlled.

## 7. Persistent storage

| Component | PVC capacity |
|---|---:|
| Prometheus | 5 GiB |
| Grafana | 1 GiB |
| Alertmanager | 1 GiB |

Prometheus retention is configured for seven days with
a 4 GB retention size limit.

The lab uses local-path storage with ReadWriteOnce access.

## 8. Application alert rules

The monitoring stack contains 225 evaluated rules across
32 rule groups:

- 139 alerting rules.
- 86 recording rules.

Five application-specific alert rules were added.

| Alert | Condition | Duration |
|---|---|---|
| ApplicationUnavailable | HTTP probe failure | 1 minute |
| ApplicationProbeMissing | Probe metric absent | 2 minutes |
| NginxInstanceDown | nginx_up equals zero | 1 minute |
| HighHTTPErrorRate | Error ratio above 5%, sufficient traffic | 2 minutes |
| HighHTTPProbeLatency | Successful probe above 250 ms | 2 minutes |

The HTTP error alert requires an estimated minimum of
100 requests over the preceding five-minute window.

These thresholds are laboratory choices rather than
production service-level objectives.

The HTTP error ratio covers the Traefik web entrypoint,
including both client and server errors.

NginxInstanceDown detects an exporter collection failure
against Nginx, but does not independently detect an
entirely missing exporter metric.

## 9. Alertmanager routing

Custom alerts use the notification=irs-webhook label.

Alertmanager routes matching notifications to the internal
webhook receiver while preserving the original default
receiver, Watchdog route and four inhibition rules.

Routing parameters include:

- Group wait: 10 seconds.
- Group interval: 30 seconds.
- Repeat interval: 4 hours.
- Resolved notifications enabled.

Six routing tests validated namespace-independent delivery
and preservation of the default routes.

## 10. Webhook security

The webhook is deployed as an internal ClusterIP Service.

Security controls include:

- Non-root execution using UID and GID 10001.
- RuntimeDefault seccomp profile.
- All Linux capabilities dropped.
- Privilege escalation disabled.
- Read-only root filesystem.
- ServiceAccount token mounting disabled.
- Restricted ingress through NetworkPolicy.
- Denied outbound connections.
- Maximum request body size of 1 MiB.
- HTTP and JSON payload validation.

Runtime security checks confirmed the configured restrictions.

Network tests confirmed that an unauthorized Pod could not
access the webhook and that the webhook could not initiate
a connection to Prometheus.

## 11. Resource optimization

Grafana initially experienced substantial CPU throttling.
Its CPU and memory limits were adjusted after measurements.

Node Exporter CPU limits were increased from 100m to 250m.
Subsequent observations showed reduced CPU throttling.
The CPUThrottlingHigh alert was no longer active during
the final monitoring audit.

The webhook was observed using approximately:

- CPU: 0.538 millicores.
- Memory: 10.68 MiB.
- Container restarts: zero.

These observations represent laboratory workloads,
not formal performance benchmarks.

## 12. End-to-end notification validation

A temporary PrometheusRule generated a synthetic incident
without interrupting production applications.

The receiver successfully recorded both firing and resolved
notifications with the same alert fingerprint.

| Event | UTC timestamp |
|---|---|
| Test started | 12:40:39 |
| Alert started | 12:41:44.744 |
| Firing notification received | 12:41:54.758580 |
| Recovery requested | 12:42:14 |
| Alert ended | 12:43:44.744 |
| Resolved notification received | 12:43:54.769852 |

Test date: 2026-12-15.

Notification delivery took approximately ten seconds
after the corresponding alert start and end timestamps.

The temporary validation rule was removed afterward.

## 13. Automated installation

Prerequisites include the existing Kubernetes cluster,
standard StorageClass, production Nginx deployment,
Traefik and the Helm validation deployment.

Install the complete monitoring stack:

    ./scripts/install-observability.sh

The orchestrator installs the core monitoring stack,
webhook, metrics NetworkPolicy, Blackbox Exporter,
PodMonitors, dashboards and custom alert rules.

Existing Grafana credentials are preserved.

Reinstallation was validated on the existing cluster
without observed workload recreation or PVC replacement.

## 14. Automated testing

Install the Python rule-testing dependency:

    python3 -m venv .venv
    source .venv/bin/activate
    python -m pip install -r monitoring/prometheus/rules/tests/requirements.txt

Validate Prometheus rules:

    ./scripts/test-prometheus-rules.sh

Validate the hardened webhook:

    ./scripts/test-alert-webhook.sh

Validate the running monitoring infrastructure:

    ./scripts/test-observability.py

Recorded results:

| Test suite | Result |
|---|---|
| Prometheus rule syntax | 5/5 |
| Prometheus test scenarios | 15/15 |
| Prometheus alert assertions | 29/29 |
| Webhook unit tests | 18/18 |
| Alertmanager routing tests | 6/6 |
| End-to-end notifications | 2/2 |
| Pre-installation health checks | 14/14 |
| Post-installation health checks | 14/14 |

The running infrastructure validation uses the Kubernetes
API service proxy and does not require local port forwarding.

## 15. Known limitations

This implementation is a production-oriented laboratory,
not a production-certified monitoring platform.

- Prometheus, Grafana, Alertmanager, Blackbox Exporter and
  the webhook use single replicas.
- Local-path persistent volumes do not provide replicated
  storage or protection against node loss.
- Internal webhook communication uses HTTP without TLS
  or application-level authentication.
- The webhook uses a single-threaded HTTP server.
- Webhook logs are not yet stored in a durable centralized
  logging system.
- NodeClockNotSynchronising alerts remain active in the
  Kind and Docker Desktop environment. They were not disabled.
- Node Exporter and the Grafana initialization container
  require exceptions to restricted Pod Security requirements.
- The observability health test uses fixed target and rule
  counts corresponding to the current lab configuration.
- The synthetic notification test does not independently
  prove detection and notification of a real HTTP outage.
- Reinstallation on an existing cluster was validated.
  Complete reconstruction from a fresh cluster remains
  to be tested.

## 16. Next steps

The next phase introduces Loki and Grafana Alloy for
centralized container log collection, storage and querying.

Structured webhook events will provide a practical use case
for correlating application alerts with operational logs.
