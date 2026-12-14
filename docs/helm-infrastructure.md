# Helm-Based Application Infrastructure

## 1. Introduction

This document describes the design, deployment, security,
and validation of a custom Helm chart for a hardened Nginx
application running on Kubernetes.

The objective is to demonstrate application lifecycle
management through reproducible deployments, configurable
infrastructure, rolling updates, and release rollback.

The experiments were conducted in an isolated validation
namespace without modifying the existing production workloads.

## 2. Environment

| Component | Configuration |
|---|---|
| Kubernetes | v1.37.0 |
| Helm | v4.3.3 |
| Cluster | kind-production-lab |
| Control plane nodes | 1 |
| Worker nodes | 2 |
| Namespace | helm-validation |
| Release | nginx-lab |
| Application | Nginx 1.28 Alpine |
| Final chart version | 0.1.2 |
| Final release revision | 10 |

The validation namespace uses the restricted Pod Security
Admission profile.

## 3. Chart Architecture

The custom chart is located in `charts/secure-nginx`.

```text
charts/secure-nginx/
├── .helmignore
├── Chart.yaml
├── values.yaml
├── files/
│   └── nginx.conf
└── templates/
    ├── _helpers.tpl
    ├── configmap.yaml
    ├── deployment.yaml
    ├── networkpolicy.yaml
    ├── service.yaml
    ├── serviceaccount.yaml
    └── NOTES.txt
```

The chart separates application configuration from Kubernetes
resource templates. Deployment parameters can be changed
without rewriting individual manifests.

```mermaid
flowchart TD
    A[Chart.yaml] --> H[Helm rendering]
    B[values.yaml] --> H
    C[Template helpers] --> H
    D[Nginx configuration] --> H
    H --> E[Deployment]
    H --> F[Service]
    H --> G[ConfigMap]
    H --> I[NetworkPolicy]
    H --> J[ServiceAccount]
```

## 4. Configuration Management

The values file exposes configurable parameters including:

- Replica count.
- Container image and pull policy.
- Application listening port.
- Service configuration.
- Resource requests and limits.
- Security contexts.
- Health probes.
- Network policies.
- Deployment strategy.
- Pod termination behavior.
- Scheduling preferences.

Template helpers provide consistent resource names, labels,
selectors, and ServiceAccount references.

A SHA-256 checksum of the rendered ConfigMap is included in
the Deployment pod template. Changes to the rendered ConfigMap
therefore trigger a new rollout.

The checksum currently includes ConfigMap metadata. A chart
version change can consequently trigger a rollout even when
the application configuration remains unchanged.

## 5. Security Architecture

### 5.1 Container Security

The Nginx container runs with the following restrictions:

| Security control | Configuration |
|---|---|
| User ID | 10001 |
| Group ID | 10001 |
| Non-root execution | Required |
| Privileged execution | Disabled |
| Privilege escalation | Disabled |
| Linux capabilities | All dropped |
| Root filesystem | Read-only |
| Seccomp | RuntimeDefault |
| ServiceAccount token mounting | Disabled |

Temporary files are stored in a dedicated emptyDir volume
mounted at `/tmp`, with a size limit of 64 MiB.

A dedicated ServiceAccount provides an explicit workload
identity without automatically mounting API credentials.

### 5.2 Resource Management

Each Nginx container uses the following resource configuration:

| Resource | Request | Limit |
|---|---|---|
| CPU | 100m | 250m |
| Memory | 64Mi | 128Mi |

These settings provide predictable resource requests and
enforce resource consumption limits.

### 5.3 Network Isolation

The NetworkPolicy restricts incoming traffic to explicitly
authorized sources and does not permit outbound connections.

The validation environment allows incoming HTTP requests
from diagnostic pods carrying the required labels.

```mermaid
flowchart LR
    A[Authorized client] --> S[ClusterIP Service]
    S --> P[NetworkPolicy]
    P --> N1[Nginx Pod 1]
    P --> N2[Nginx Pod 2]
    P --> N3[Nginx Pod N]
    U[Unauthorized client] -. Blocked .-> P
```

The Service exposes port 80 and forwards traffic through the
named container port `http`.

Traefik access is configurable and remains disabled by
default for this validation release.

## 6. Initial Deployment

The initial chart version was 0.1.0.

Static validation was performed before installing the release.

```bash
helm lint charts/secure-nginx --strict

helm template nginx-lab charts/secure-nginx \
  --namespace helm-validation
```

Installation was performed using an explicit Kubernetes context.

```bash
helm install nginx-lab charts/secure-nginx \
  --kube-context kind-production-lab \
  --namespace helm-validation \
  --wait \
  --timeout 5m
```

The initial deployment contained three Nginx replicas
distributed across the two worker nodes.

The initial functional and security experiments recorded
75 successful checks covering HTTP access, network isolation,
container restrictions, and outbound traffic filtering.

These checks include overlapping validation controls and
should not be interpreted as 75 independent security properties.

## 7. Horizontal Scaling

The first Helm upgrade increased the replica count from
three to five.

```bash
helm upgrade nginx-lab charts/secure-nginx \
  --kube-context kind-production-lab \
  --namespace helm-validation \
  --reuse-values \
  --set replicaCount=5 \
  --rollback-on-failure \
  --wait \
  --timeout 5m
```

The existing ReplicaSet was preserved, and two additional
pods were created.

All three original pod UIDs remained unchanged.

The HTTP continuity experiment produced the following results:

| Metric | Result |
|---|---|
| Successful requests | 90 |
| Failed requests | 0 |
| Observed success rate | 100% |

Horizontal scaling increased application capacity without
requiring replacement of the existing pods.

## 8. Rolling Update Experiment

The next experiment changed the Nginx listening port from
8080 to 9090.

This modification affected both the application configuration
and the Deployment pod template.

Kubernetes created a new ReplicaSet and progressively
replaced the existing pods.

The Helm upgrade completed successfully. However, the
independent HTTP continuity test detected three failed requests.

| Metric | Result |
|---|---|
| Successful requests | 117 |
| Failed requests | 3 |
| Observed success rate | 97.50% |

This experiment demonstrated that a successful Kubernetes
rollout does not necessarily imply uninterrupted application
availability.

## 9. NetworkPolicy Optimization

### 9.1 Initial Limitation

The original NetworkPolicy used a numerical destination port.

```yaml
ports:
  - protocol: TCP
    port: 9090
```

During a rolling update, old and new pods may coexist while
using different listening ports.

Changing the numerical NetworkPolicy port can therefore
make the old application instances unreachable.

```mermaid
flowchart TD
    S[Service port 80] --> P[Policy port 9090]
    P -. Potentially blocked .-> A[Old pod port 8080]
    P --> B[New pod port 9090]
```

This behavior was identified as a plausible contributor to
the initial HTTP failures.

The available measurements do not establish the exact cause
of each failed request.

### 9.2 Named Port Configuration

Chart version 0.1.1 replaced the numerical NetworkPolicy
port with a named port.

```yaml
ports:
  - protocol: TCP
    port: http
```

Both the Service and NetworkPolicy now reference the
container port named `http`.

```mermaid
flowchart TD
    S[Service port 80] --> P[Policy named port http]
    P --> A[Old pod http equals 8080]
    P --> B[New pod http equals 9090]
```

The correction was tested with both application ports.

Two rolling updates produced identical results:

| Direction | Successful | Failed |
|---|---|---|
| 9090 to 8080 | 119 | 1 |
| 8080 to 9090 | 119 | 1 |

The combined observed request success rate was 99.17%.

The correction was retained, but further availability
improvements were required.

## 10. Availability Optimization

Chart version 0.1.2 introduced configurable deployment
and termination settings.

```yaml
deploymentStrategy:
  maxUnavailable: 0
  maxSurge: 1
  minReadySeconds: 10

termination:
  gracePeriodSeconds: 30
  preStopDelaySeconds: 5
```

### 10.1 Maximum Unavailable Replicas

Setting `maxUnavailable` to zero prevents the Deployment
controller from intentionally reducing the number of
available replicas below the desired count during a normal
rolling update.

This does not prevent independent node or application failures.

### 10.2 Maximum Surge

Setting `maxSurge` to one limits the number of additional
non-terminating replicas created during the rollout.

This produces a more controlled replacement sequence.
Terminating pods can temporarily increase the total pod count.

### 10.3 Minimum Readiness Duration

A new pod must remain Ready for at least ten seconds before
the Deployment considers it available.

This provides a stabilization interval before the next
replacement operation.

### 10.4 Graceful Termination

The preStop hook executes:

```yaml
lifecycle:
  preStop:
    exec:
      command:
        - sleep
        - "5"
```

The delay gives Kubernetes networking components additional
time to propagate endpoint changes before Nginx receives
its termination signal.

The termination grace period is explicitly set to 30 seconds.

```mermaid
flowchart TD
    A[Create replacement pod] --> B[Readiness probe succeeds]
    B --> C[Minimum readiness duration]
    C --> D[Replacement becomes available]
    D --> E[Old pod termination starts]
    E --> F[PreStop delay]
    F --> G[Container termination]
```

These mechanisms reduce the risk of request interruption,
but they do not provide an absolute availability guarantee.

## 11. Experimental Results

### 11.1 HTTP Continuity

| Experiment | Chart | Successful | Failed | Success rate |
|---|---|---|---|---|
| Horizontal scaling | 0.1.0 | 90 | 0 | 100% |
| Initial rolling update | 0.1.0 | 117 | 3 | 97.50% |
| Corrected rolling update | 0.1.1 | 119 | 1 | 99.17% |
| Corrected reverse update | 0.1.1 | 119 | 1 | 99.17% |
| Optimized rolling update | 0.1.2 | 180 | 0 | 100% |
| Optimized reverse update | 0.1.2 | 180 | 0 | 100% |
| Optimized rollback | 0.1.2 | 180 | 0 | 100% |
| Total | | 985 | 5 | 99.49% |

The final chart version completed two rolling updates and
one rollback with 540 successful HTTP requests and no
observed failures.

### 11.2 Deployment Duration

| Operation | Measured duration |
|---|---|
| Rolling update with v0.1.1 | 13 seconds |
| Optimized rolling update | 76 seconds |
| Optimized reverse update | 81 seconds |
| Optimized rollback | 78 seconds |

The optimized strategy increases deployment duration in
exchange for improved observed application continuity.

### 11.3 Measurement Method

HTTP requests were generated from an authorized diagnostic
pod using wget.

Each request used a two-second network timeout setting,
followed by a one-second interval before the next request.

No application-level retry loop was added to hide failures.

The tests included requests before, during, and after the
deployment operations.

The reported success rates describe sampled HTTP requests,
not continuous time-based availability or a production SLA.

## 12. Release History and Rollback

| Revision | Chart | Replicas | Port | Operation |
|---|---|---|---|---|
| 1 | 0.1.0 | 3 | 8080 | Installation |
| 2 | 0.1.0 | 5 | 8080 | Horizontal scaling |
| 3 | 0.1.0 | 5 | 9090 | Initial rolling update |
| 4 | 0.1.1 | 5 | 9090 | NetworkPolicy correction |
| 5 | 0.1.1 | 5 | 8080 | Corrected update |
| 6 | 0.1.1 | 5 | 9090 | Reverse update |
| 7 | 0.1.2 | 5 | 9090 | Availability optimization |
| 8 | 0.1.2 | 5 | 8080 | Optimized update |
| 9 | 0.1.2 | 5 | 9090 | Optimized reverse update |
| 10 | 0.1.2 | 5 | 8080 | Rollback to revision 8 |

The rollback was performed using:

```bash
helm rollback nginx-lab 8 \
  --kube-context kind-production-lab \
  --namespace helm-validation \
  --wait \
  --timeout 5m
```

Helm created revision 10 from the configuration stored in
revision 8.

The restored release retained:

- Five available Nginx replicas.
- Application listening port 8080.
- The original ClusterIP Service address.
- Named-port NetworkPolicy configuration.
- Optimized deployment and termination settings.

The rollback completed in 78 seconds with no observed HTTP
request failures.

```mermaid
flowchart LR
    A[Revision 8 - port 8080]
    A --> B[Revision 9 - port 9090]
    B --> C[Revision 10 - rollback to 8]
    C --> D[Restored port 8080]
```

## 13. Automated Release Validation

The reusable validation script is located at:

```text
scripts/test-helm-release.py
```

The script uses the Python standard library and executes
Helm and kubectl commands against an explicit cluster context.

It performs non-destructive validation of the deployed
application.

### 13.1 Positive Validation

```bash
python3 scripts/test-helm-release.py \
  --context kind-production-lab \
  --namespace helm-validation \
  --release nginx-lab \
  --expected-replicas 5 \
  --expected-port 8080 \
  --expected-version 0.1.2
```

| Validation category | Checks |
|---|---|
| Static chart validation | 2 |
| Helm release validation | 4 |
| Deployment validation | 11 |
| Security validation | 9 |
| Network validation | 9 |
| Runtime pod validation | 21 |
| HTTP access validation | 3 |
| Total | 59 |

Observed result:

```text
Passed checks: 59
Failed checks: 0
Total checks: 59
Exit status: 0
```

### 13.2 Negative Validation

The script was also executed with an intentionally incorrect
expected application port.

```bash
python3 scripts/test-helm-release.py \
  --context kind-production-lab \
  --namespace helm-validation \
  --release nginx-lab \
  --expected-replicas 5 \
  --expected-port 9090 \
  --expected-version 0.1.2
```

Observed result:

```text
Passed checks: 51
Failed checks: 8
Total checks: 59
Exit status: 1
```

All eight expected configuration mismatches were detected:

- Helm container port.
- Deployment container port.
- EndpointSlice port.
- Nginx listening port in each of the five pods.

No application configuration was changed during this test.

### 13.3 Helm Compatibility

An initial implementation assumed that `helm status` JSON
included chart metadata.

The installed Helm version did not expose the expected
JSON field.

The script was corrected to retrieve the installed chart
identifier from `helm list -o json`.

This correction was validated by the successful positive
and negative tests.

## 14. Infrastructure Integrity

After completing the Helm experiments, the following
infrastructure checks were performed:

| Component | Observed state |
|---|---|
| Kubernetes nodes | 3/3 Ready |
| Production namespace pods | 7/7 Running and Ready |
| Production Nginx deployment | 3/3 available |
| Storage application | 1/1 available |
| StatefulSet pods | 2/2 Ready |
| Persistent volume claims | 3/3 Bound |
| Traefik release | Revision 6 deployed |
| Encryption laboratory API | Ready |
| Helm validation deployment | 5/5 available |

No degradation was observed in these final checks.

The PVC status checks confirm that claims remained bound,
but do not independently verify their stored data.

## 15. Limitations and Future Improvements

The infrastructure is a local Kubernetes laboratory rather
than a production multi-control-plane environment.

The continuity experiments use sampled HTTP requests from
a single diagnostic client.

Additional improvements include:

- Higher-concurrency load testing.
- Continuous request latency measurements.
- Application error-rate monitoring.
- Pod disruption budgets.
- Improved replica placement across failure domains.
- Immutable or versioned application configuration.
- Configuration-only checksum calculation.
- Automated creation of diagnostic test workloads.
- Runtime verification of the full security policy.
- Integration of validation scripts into CI/CD.
- Automated upgrade and rollback testing.
- GitOps-based release management.

The validation script currently targets the hardened Nginx
chart and depends on existing diagnostic pods.

Its negative HTTP test verifies an observed timeout, but
does not independently prove the complete absence of
alternative network paths or policies.

The Helm rollback restores Kubernetes release configuration.
It does not restore persistent application data or replace
a disaster recovery procedure.

## 16. Conclusion

The Helm implementation demonstrates reproducible application
deployment, configurable security controls, horizontal
scaling, controlled rolling updates, and release rollback.

The initial experiments identified application availability
limitations despite successful infrastructure operations.

Successive improvements to network policy configuration,
deployment strategy, and termination behavior produced
540 successful HTTP requests without observed failures
across the final upgrade and rollback experiments.

The automated validation script provides a reusable
foundation for infrastructure regression testing and
future CI/CD integration.

The next infrastructure phase focuses on observability
through metrics collection, dashboards, and alerting.
