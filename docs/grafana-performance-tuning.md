# Grafana Performance Troubleshooting and Resource Optimization

## 1. Context

Grafana was deployed as part of kube-prometheus-stack
version 96.2.1 on a three-node Kind Kubernetes cluster.

The laboratory runs on an ARM64 Mac with 16 GiB of physical
memory and approximately 7.75 GiB allocated to Docker Desktop.

Although the monitoring stack was operational, Grafana
exhibited significant navigation delays, slow API responses,
and internal request timeouts.

## 2. Observed Symptoms

The following symptoms were identified:

- Slow dashboard navigation.
- Delayed datasource configuration pages.
- HTTP 504 responses.
- Internal request deadline errors.
- Authentication and session renewal delays.
- Slow database-related operations.

An initial Grafana health endpoint request took approximately
9.266 seconds, while the Prometheus readiness endpoint
responded in approximately 4.956 milliseconds.

These endpoints perform different operations, so their
response times are not directly equivalent benchmarks.

## 3. Diagnostic Method

The investigation combined:

- Docker container resource statistics.
- Kubernetes Deployment and Pod inspection.
- Grafana application logs.
- Prometheus queries.
- Repeated HTTP response-time measurements.

The objective was to identify resource constraints before
changing the infrastructure configuration.

## 4. Prometheus Resource Analysis

### 4.1 CPU Consumption

```promql
1000 * sum(
  rate(container_cpu_usage_seconds_total{
    namespace="monitoring",
    container="grafana"
  }[5m])
)
```

Observed CPU consumption: 499.986 millicores.

The configured CPU limit was 500 millicores.

### 4.2 CPU Throttling

```promql
100 *
sum(
  rate(container_cpu_cfs_throttled_periods_total{
    namespace="monitoring",
    container="grafana"
  }[5m])
)
/
sum(
  rate(container_cpu_cfs_periods_total{
    namespace="monitoring",
    container="grafana"
  }[5m])
)
```

The observed throttling ratio reached 100 percent.

This indicates that every measured CPU scheduling period
experienced throttling during the observation window.

It does not mean that Grafana was prevented from executing
for the entire duration of the measurement.

### 4.3 Memory Consumption

```promql
container_memory_working_set_bytes{
  namespace="monitoring",
  container="grafana"
} / 1024 / 1024
```

Observed memory working set: 332.352 MiB.

Configured memory limit: 384 MiB.

The container consumed approximately 86.55 percent of its
configured memory limit.

## 5. Identified Resource Bottleneck

The CPU measurements demonstrated sustained consumption
close to the configured container limit.

The observed CPU throttling was consistent with a resource
allocation bottleneck.

Memory consumption was also relatively close to its limit.

The investigation did not independently exclude other
contributors, such as database activity, storage latency,
initialization tasks, or changing application workloads.

## 6. Configuration Optimization

The Helm configuration was updated in:

```text
monitoring/prometheus/values.yaml
```

The Grafana resource configuration changed as follows:

| Resource | Previous | Optimized |
|---|---|---|
| CPU request | 100m | 250m |
| CPU limit | 500m | 2000m |
| Memory request | 128Mi | 256Mi |
| Memory limit | 384Mi | 768Mi |

The optimized configuration allows Grafana to handle
temporary computational demand while maintaining explicit
resource boundaries.

The configuration was applied using Helm rather than an
imperative Kubernetes Deployment modification.

This preserves reproducibility and configuration consistency
with the Git repository.

## 7. Helm Upgrade

```bash
helm upgrade monitoring \
  prometheus-community/kube-prometheus-stack \
  --kube-context kind-production-lab \
  --namespace monitoring \
  --version 96.2.1 \
  --values monitoring/prometheus/values.yaml \
  --reset-values \
  --rollback-on-failure \
  --wait \
  --wait-for-jobs \
  --timeout 10m
```

The upgrade successfully created release revision 2.

The installed chart version remained unchanged.

Kubernetes reported the expected CPU and memory resource
configuration for the Grafana container.

## 8. Experimental Performance Results

Five sequential HTTP requests were sent to the Grafana
health endpoint before and after the configuration change.

```bash
for i in 1 2 3 4 5; do
  curl -fsS --max-time 30 \
    -o /dev/null \
    -w "Request $i: %{time_total}s\n" \
    http://127.0.0.1:3000/api/health

  sleep 1
done
```

### 8.1 Response Times

| Request | Before (ms) | After (ms) |
|---|---:|---:|
| 1 | 1557.962 | 2.252 |
| 2 | 986.869 | 3.544 |
| 3 | 3671.192 | 5.168 |
| 4 | 1674.322 | 3.489 |
| 5 | 583.519 | 4.035 |
| Mean | 1694.773 | 3.698 |
| Median | 1557.962 | 3.544 |

The observed mean response time decreased by approximately
99.78 percent.

The measured acceleration factor was approximately 458.

### 8.2 Resource Measurements

| Metric | Before | After |
|---|---:|---:|
| CPU usage | 499.986m | 11.726m |
| CPU throttling | 100% | 0% |
| Memory working set | 332.352 MiB | 462.520 MiB |
| CPU limit | 500m | 2000m |
| Memory limit | 384 MiB | 768 MiB |
| Available monitoring targets | 22 | 22 |

The optimized Grafana container exhibited no CPU throttling
during the subsequent measurement window.

Grafana navigation also became noticeably more responsive,
and the Kubernetes cluster dashboard displayed live metrics.

## 9. Troubleshooting Workflow

```mermaid
flowchart TD
    A[Slow Grafana navigation] --> B[Inspect application logs]
    B --> C[Measure HTTP response times]
    C --> D[Query Prometheus metrics]
    D --> E[Identify CPU throttling]
    E --> F[Update Helm resource configuration]
    F --> G[Apply Helm upgrade]
    G --> H[Measure performance again]
    H --> I[Validate monitoring targets]
    I --> J[Document configuration and results]
```

## 10. Limitations

The response-time benchmark contains only five sequential
requests per configuration.

The measurements were not conducted under an identical,
controlled workload.

The before and after measurements may also reflect changes
in initialization activity, cache state, and background
operations.

Both CPU and memory configuration were modified during
the same upgrade.

Consequently, the individual contribution of each resource
change cannot be isolated from this experiment.

The measured acceleration applies to the Grafana health
endpoint and should not be generalized to all dashboard
queries or production workloads.

Additional improvements could include:

- Controlled concurrent request benchmarks.
- Dashboard-specific latency measurements.
- Longer resource observation windows.
- CPU-only and memory-only comparison experiments.
- Database and storage latency monitoring.
- Resource profiling during sustained application load.

## 11. Conclusion

The investigation identified CPU throttling as a significant
resource constraint affecting Grafana.

Updating the Helm resource configuration was followed by
a substantial improvement in observed HTTP response times,
the disappearance of measured CPU throttling, and more
responsive dashboard navigation.

All 22 configured Prometheus targets remained available
during the subsequent validation.

This experiment demonstrates a practical observability-driven
troubleshooting workflow using Kubernetes, Helm, Prometheus,
Grafana, and reproducible infrastructure configuration.
