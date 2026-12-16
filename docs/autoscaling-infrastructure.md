# Kubernetes Autoscaling Infrastructure

## 1. Overview

This infrastructure implements secure resource monitoring and
horizontal workload autoscaling in the production-lab Kubernetes cluster.

The main objectives are:

- Collect CPU and memory metrics from Kubernetes nodes and Pods.
- Authenticate Kubelet endpoints using trusted TLS certificates.
- Restrict Metrics Server network access and Kubernetes permissions.
- Automatically adjust Nginx replicas according to CPU utilization.
- Observe scaling behavior through Prometheus and Grafana.
- Provide reproducible installation and automated validation.

The implementation uses a local multi-node KIND cluster to reproduce
production-oriented infrastructure patterns.

## 2. Architecture

```mermaid
flowchart TD
    K1[Control Plane Kubelet]
    K2[Worker 1 Kubelet]
    K3[Worker 2 Kubelet]

    MS[Metrics Server]
    API[Kubernetes Metrics API]
    HPA[Horizontal Pod Autoscaler]
    DEP[Nginx Deployment]
    SVC[Nginx Service]
    LG[HTTP Load Generator]

    KAPI[Kubernetes API Server]
    KSM[Kube State Metrics]
    PROM[Prometheus]
    GRAF[Grafana]
    BB[Blackbox Exporter]

    MS -->|Verified TLS| K1
    MS -->|Verified TLS| K2
    MS -->|Verified TLS| K3

    API --> MS
    HPA --> API
    HPA -->|Adjust replicas| DEP

    LG --> SVC
    SVC --> DEP

    KSM -->|Read Kubernetes state| KAPI
    PROM --> KSM
    PROM --> K1
    PROM --> K2
    PROM --> K3
    PROM --> BB
    BB --> SVC
    GRAF --> PROM
```

Metrics Server provides resource metrics to the Kubernetes Metrics API.
The Horizontal Pod Autoscaler uses these metrics to calculate the
desired number of Nginx replicas.

Prometheus and Grafana provide independent historical monitoring.
They are not required for the HPA scaling decisions.

## 3. Component Versions

| Component | Version |
|-----------|---------|
| Kubernetes | v1.37.0 |
| KIND | v0.33.0 |
| Helm | 4.3.3 |
| Metrics Server chart | 3.14.0 |
| Metrics Server application | 0.9.0 |
| Grafana | 13.4.0 |
| Prometheus | 3.17.0 |

Metrics Server uses a versioned container image pinned by SHA-256 digest.

## 4. Kubelet TLS Security

The original KIND Kubelet serving certificates were not suitable
for Metrics Server verification against the Kubernetes cluster CA.

The Kubelet configuration was updated to enable:

```yaml
serverTLSBootstrap: true
```

Each node submitted a serving certificate signing request.

Before approval, the following properties were reviewed:

- Certificate signer.
- Requesting node identity.
- Certificate subject.
- DNS subject alternative names.
- IP subject alternative names.
- Requested key usages.
- Certificate request signature.

Only the individually reviewed serving CSRs were approved.

All three Kubelets subsequently presented certificates trusted by
the Kubernetes cluster CA.

### Certificate verification

Run:

```bash
python3 scripts/check-kubelet-tls.py kind-production-lab
```

Observed result:

- Control plane: PASS
- Worker 1: PASS
- Worker 2: PASS
- Total: 3/3

Metrics Server does not use the kubelet-insecure-tls option.

The KIND configuration also enables serving certificate bootstrap
for future cluster creation.

Serving CSR approval remains a manual administrative operation.

## 5. Metrics Server Configuration

Metrics Server is deployed in the dedicated metrics-system namespace.

| Setting | Value |
|---------|-------|
| Replicas | 1 |
| Service type | ClusterIP |
| Service port | 443 |
| Container port | 10250 |
| Metric resolution | 15 seconds |
| CPU request | 100m |
| CPU limit | 300m |
| Memory request | 200Mi |
| Memory limit | 300Mi |

The aggregated Metrics API is registered as:

`v1beta1.metrics.k8s.io`

TLS verification is enabled both between the API aggregation layer
and Metrics Server, and between Metrics Server and the Kubelets.

The Helm-managed serving certificate configuration uses a
365-day certificate duration.

Certificate expiration and rotation must be monitored operationally.

## 6. Container Security

The Metrics Server workload uses:

- Dedicated ServiceAccount.
- Restricted Pod Security Admission.
- Non-root execution.
- UID and GID 1000.
- Read-only root filesystem.
- Disabled privilege escalation.
- All Linux capabilities dropped.
- RuntimeDefault seccomp profile.
- Disabled host networking.
- Bounded temporary storage.
- CPU and memory requests and limits.

Runtime inspection confirmed the expected process identity,
capability restrictions, seccomp configuration and filesystem
mount permissions.

## 7. RBAC

Metrics Server requires read access to Kubernetes resources
used for resource discovery and metrics collection.

The following read permissions were validated:

- Nodes.
- Node metrics.
- Pods.
- Namespaces.
- ConfigMaps.

Negative authorization tests confirmed that Metrics Server
cannot perform the following operations:

- Read or list Secrets.
- Delete Pods.
- Create Deployments.
- Update Nodes.
- Create ClusterRoleBindings.

All 11 authorization checks passed.

ConfigMap access follows the installed Helm chart permissions
and remains a potential area for further least-privilege review.

## 8. Network Isolation

The metrics-system namespace uses default-deny network policies.

Explicit rules authorize the required communication paths.

| Source | Destination | Port |
|--------|-------------|------|
| Control plane | Metrics Server | TCP 10250 |
| Metrics Server | Kubernetes API Service | TCP 443 |
| Metrics Server | Kubernetes API endpoint | TCP 6443 |
| Metrics Server | Kubelet endpoints | TCP 10250 |
| Metrics Server | CoreDNS | TCP/UDP 53 |

Node addresses and Kubernetes API endpoints are discovered dynamically.

The policy generator is available at:

`scripts/generate-metrics-server-policy.py`

Example:

```bash
python3 scripts/generate-metrics-server-policy.py \
  kind-production-lab
```

The generated policies use individual IP address ranges rather than
broad network ranges.

Network policies must be regenerated if the cluster topology changes.

Node-originated traffic remains subject to Kubernetes networking
semantics and the behavior of the installed network implementation.

## 9. Horizontal Pod Autoscaler

The HPA manages the production Nginx Deployment.

Configuration:

| Parameter | Value |
|-----------|-------|
| API version | autoscaling/v2 |
| HPA name | nginx-hpa |
| Target | Deployment/nginx |
| Minimum replicas | 3 |
| Maximum replicas | 6 |
| Metric | ContainerResource CPU |
| Target container | nginx |
| CPU utilization target | 60% |

The Nginx container requests 100m CPU.

A utilization target of 60 percent therefore corresponds to
an average utilization of approximately 60m CPU per Nginx container.

The HPA uses the Nginx container metric rather than the combined
CPU consumption of Nginx and its Prometheus exporter sidecar.

## 10. Scaling Behavior

### Scale-up

- Stabilization window: 0 seconds.
- Maximum increase: 2 Pods per 30-second policy period.

### Scale-down

- Stabilization window: 120 seconds.
- Maximum reduction: 1 Pod per 60-second policy period.

The scale-down configuration limits rapid capacity reductions
after temporary decreases in CPU utilization.

The observed replica sequence was:

```mermaid
flowchart LR
    A[3 replicas] --> B[4 replicas]
    B --> C[6 replicas]
    C --> D[5 replicas]
    D --> E[4 replicas]
    E --> F[3 replicas]
```

No manual replica adjustment was required during the experiment.

## 11. Secure HTTP Load Generator

A dedicated Python HTTP load generator was created to validate
autoscaling under controlled laboratory traffic.

Source directory:

`autoscaling/load-testing/`

The generator uses the Python standard library and supports
configurable concurrency and bounded execution duration.

Security controls include:

- Non-root execution.
- Read-only root filesystem.
- Disabled ServiceAccount token mounting.
- Disabled privilege escalation.
- Dropped Linux capabilities.
- RuntimeDefault seccomp profile.
- Pinned container image.
- Dedicated NetworkPolicies.
- CPU and memory limits.

The generator accesses the internal Nginx Service rather than
the external Gateway.

The load generator is deployed only when required for testing.

## 12. Experimental Results

### Initial connectivity test

| Metric | Result |
|--------|--------|
| Concurrent workers | 2 |
| Duration | 10 seconds |
| Total requests | 89,357 |
| Successful HTTP responses | 89,357 |
| HTTP errors | 0 |
| Connection errors | 0 |
| Average throughput | 8,935.38 requests/s |
| Success rate | 100% |

### Sustained autoscaling test

| Metric | Result |
|--------|--------|
| Concurrent workers | 4 |
| Duration | 180 seconds |
| Total requests | 1,657,708 |
| Successful HTTP responses | 1,657,708 |
| HTTP errors | 0 |
| Connection errors | 0 |
| Average throughput | 9,209.43 requests/s |
| Success rate | 100% |
| Maximum observed HPA CPU utilization | 102% |
| Maximum replica count | 6 |
| Nginx container restarts | 0 |

All six Nginx Pods reached the Running and Ready states.

The HPA increased the replica count automatically when CPU
utilization exceeded the configured target.

After traffic generation stopped, the workload progressively
returned to three replicas.

The measured throughput represents a local laboratory benchmark
and must not be interpreted as production capacity.

Persistent HTTP connections can also influence traffic distribution
between individual replicas.

## 13. Availability and Recovery

The HTTP load test completed without HTTP or connection errors
during the observed scale-up experiment.

Blackbox Exporter continued monitoring the internal Service
and external Gateway during the autoscaling cycle.

No failed probes were visible in the reviewed dashboard history.

These periodic probes provide sampled availability measurements.
They do not establish uninterrupted availability between samples.

Continuous request testing during scale-down and sustained
Gateway-based load testing remain future validation activities.

After the experiment:

- Nginx returned to three available replicas.
- Temporary load generation resources were removed.
- Dedicated temporary NetworkPolicies were removed.
- All 35 expected Prometheus targets were healthy.
- Existing storage and monitoring workloads remained operational.

## 14. Grafana Dashboard

The Kubernetes Autoscaling Overview dashboard contains
14 panels and 19 PromQL queries.

Dashboard UID:

`irs-autoscaling-overview`

The dashboard displays:

- Current and desired replicas.
- Minimum and maximum replicas.
- Current and target CPU utilization.
- HPA operational conditions.
- Historical replica changes.
- CPU consumption per Nginx Pod.
- Scaling limitations.
- HTTP probe availability.
- HTTP response time.

The dashboard is provisioned automatically through a Kubernetes
ConfigMap managed with Kustomize.

All 19 queries were validated successfully.

The deployed ConfigMap content was confirmed to match
the local dashboard JSON configuration.

## 15. Automated Installation

The complete installation procedure is implemented in:

`scripts/install-autoscaling.sh`

Prerequisites:

- Running production-lab cluster.
- Available Nginx Deployment and Service.
- Existing monitoring infrastructure.
- Trusted Kubelet serving certificates.
- kubectl, Helm, Docker and Python.
- PyYAML installed in the Python environment.

Run:

```bash
./scripts/install-autoscaling.sh
```

The installer performs:

1. Dependency and cluster readiness checks.
2. Live Kubelet certificate verification.
3. Helm repository configuration.
4. Namespace creation.
5. Dynamic NetworkPolicy generation.
6. Metrics Server installation or upgrade.
7. Aggregated Metrics API validation.
8. Resource metrics availability checks.
9. HPA deployment.
10. Grafana dashboard provisioning.

Reinstallation successfully upgraded the Helm release from
revision 1 to revision 2.

The existing Metrics Server Pod was preserved without restarts.

The HPA and dashboard configuration remained unchanged.

## 16. Automated Validation

Run:

```bash
./scripts/test-autoscaling.py
```

The validation script checks:

- Kubelet TLS certificates.
- Metrics Server availability.
- Aggregated Metrics API.
- Container security configuration.
- Network policies.
- RBAC permissions.
- Node and Pod metrics.
- HPA configuration and conditions.
- Grafana dashboard configuration.

Observed results:

| Validation suite | Passed |
|------------------|--------|
| Autoscaling | 43/43 |
| Observability | 14/14 |
| Logging | 20/20 |
| Total | 77/77 |

The validation is non-destructive and does not generate
additional HTTP load.

## 17. Operational Commands

Inspect resource utilization:

```bash
kubectl --context kind-production-lab top nodes

kubectl --context kind-production-lab \
  -n production top pods --containers
```

Monitor the HPA:

```bash
kubectl --context kind-production-lab \
  -n production get hpa nginx-hpa --watch
```

Inspect scaling conditions and events:

```bash
kubectl --context kind-production-lab \
  -n production describe hpa nginx-hpa
```

Deploy the temporary load generator:

```bash
kubectl --context kind-production-lab \
  apply -k autoscaling/load-testing/
```

Wait for the generator:

```bash
kubectl --context kind-production-lab \
  -n production wait \
  --for=condition=Ready \
  pod/hpa-load-generator \
  --timeout=120s
```

Run the sustained laboratory test:

```bash
kubectl --context kind-production-lab \
  -n production exec hpa-load-generator -- \
  python -B /app/load-generator.py \
  --workers 4 \
  --duration 180
```

Remove temporary testing resources:

```bash
kubectl --context kind-production-lab \
  delete -k autoscaling/load-testing/
```

## 18. Limitations and Future Improvements

The implementation has the following limitations:

- Metrics Server currently uses a single replica.
- Serving certificate approval requires manual administration.
- Certificate renewal procedures require further validation.
- Fresh-cluster installation has not yet been validated.
- Network policies depend on discovered cluster topology.
- HTTP load testing targets an internal Service.
- Load generation has bounded duration and concurrency,
  but does not currently enforce a fixed request rate.
- Continuous HTTP testing during scale-down remains outstanding.
- The existing observability regression suite expects the
  baseline number of Prometheus targets.
- Some existing dashboard thresholds assume three Nginx replicas.
- Node clock synchronization warnings remain present in KIND.
- Cluster capacity is limited by the Docker Desktop environment.

Future GitOps integration must avoid reconciliation conflicts
between the HPA and declarative Deployment replica settings.

## 19. Conclusion

The autoscaling infrastructure demonstrates secure resource
metrics collection, container-level CPU-based scaling and
historical visualization of workload capacity.

The experimental workload successfully scaled from three to
six replicas before returning automatically to its initial size.

More than 1.65 million HTTP requests completed successfully
during the sustained load experiment.

The implementation combines TLS verification, RBAC, network
isolation, container hardening, automated installation and
non-destructive infrastructure validation.

It provides a foundation for the next project phase:
declarative infrastructure management with Argo CD and GitOps.
