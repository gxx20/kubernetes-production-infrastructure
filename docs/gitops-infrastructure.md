# GitOps Infrastructure with Argo CD

## 1. Objectives

This phase introduces a declarative GitOps delivery model
for the Kubernetes production infrastructure laboratory.

The main objectives are to:

- Use Git as the source of truth for application configuration.
- Automate application deployment and reconciliation.
- Detect and correct configuration drift.
- Validate automated pruning and Git-based rollback.
- Preserve Horizontal Pod Autoscaler ownership.
- Restrict Argo CD privileges and network access.
- Integrate GitOps monitoring with Prometheus and Grafana.
- Provide reproducible installation and validation procedures.

The implementation manages an isolated validation workload
rather than adopting the existing production applications.

## 2. Technology Stack

| Component | Version |
|---|---|
| Kubernetes | v1.37.0 |
| Helm | v4.3.3 |
| Argo CD Helm chart | 10.20.12 |
| Argo CD server | v3.6.6 |
| Argo CD CLI | v3.6.7 |
| Redis | 8.6.4-alpine |
| Git repository | GitHub private repository |
| Monitoring | Prometheus and Grafana |
| Configuration management | YAML and Kustomize |
| Automation | Bash and Python |

Argo CD and Redis container images are pinned by digest
to improve deployment reproducibility.

## 3. Architecture

```mermaid
flowchart TD
    DEV[Infrastructure administrator]
    GIT[Private GitHub repository]
    REPO[Argo CD Repository Server]
    CTRL[Application Controller]
    API[Argo CD API Server]
    REDIS[Redis cache]
    K8S[Kubernetes API]
    APP[GitOps Nginx workload]
    HPA[Horizontal Pod Autoscaler]
    PROM[Prometheus]
    GRAF[Grafana]

    DEV --> GIT
    DEV --> API
    REPO -->|Read-only SSH| GIT
    CTRL --> REPO
    API --> REPO
    CTRL --> REDIS
    API --> REDIS
    REPO --> REDIS
    CTRL --> K8S
    API --> K8S
    K8S --> APP
    HPA --> K8S
    PROM --> CTRL
    PROM --> API
    PROM --> REPO
    GRAF --> PROM
```

Argo CD compares the desired configuration stored in Git
with the actual Kubernetes resources.

The application controller performs reconciliation, while
the repository server retrieves and processes Git manifests.

Redis provides caching services. The API server exposes
the administrative interface and application information.

## 4. Namespace Isolation

Two dedicated namespaces are used:

| Namespace | Purpose |
|---|---|
| argocd | GitOps control plane |
| gitops-validation | Isolated application validation |

Both namespaces enforce the restricted Pod Security Standard.

The existing production namespace remains outside the
management scope of Argo CD.

This separation reduces the impact of configuration errors
and prevents experimental GitOps operations from modifying
the existing production workloads.

## 5. Private Git Repository

The repository is hosted privately on GitHub.

Argo CD authenticates using a dedicated Ed25519 SSH deploy key.

Security controls include:

- Read-only repository permissions.
- SSH host key verification.
- Private key storage outside tracked Git files.
- Local private key permissions set to 0600.
- Kubernetes repository credentials stored in a Secret.
- Secret scanning with Gitleaks.

The private key is excluded through the .local-secrets/
entry in .gitignore.

Gitleaks detected the expected local private key during a
full working-directory scan. Separate scans of the tracked
repository contents and GitOps scripts found no secrets.

The local detection does not constitute evidence of a
credential disclosure through Git.

## 6. Role-Based Access Control

The Argo CD application controller is authorized to manage:

- Deployments.
- Services.
- ConfigMaps.

These permissions are limited to the gitops-validation
namespace.

Read access to Pods, ReplicaSets and Events supports
application health assessment and reconciliation.

The API server has read-only workload permissions in the
validation namespace.

Negative authorization tests confirmed that the application
controller cannot:

- Create Deployments in the production namespace.
- Read production Secrets.
- Read Secrets in the validation namespace.
- Create ClusterRoleBindings.

Strict RBAC-aware resource discovery is enabled through
resource.respectRBAC: strict.

The active Argo CD control-plane components retain certain
permissions inside their own namespace. These permissions
must be considered when evaluating the impact of a
control-plane compromise.

## 7. AppProject Restrictions

The infrastructure-validation AppProject restricts:

| Attribute | Allowed value |
|---|---|
| Source repository | Dedicated private GitHub repository |
| Destination cluster | Local Kubernetes API |
| Destination namespace | gitops-validation |
| Cluster-scoped resources | None |
| Namespaced resources | Deployment, Service, ConfigMap |

Orphaned resource warnings are enabled.

The default AppProject is explicitly hardened:

- No authorized source repositories.
- No authorized destinations.
- No authorized cluster-scoped resources.
- All namespaced resource types denied.

Kubernetes RBAC and AppProject restrictions provide
independent authorization boundaries.

## 8. ApplicationSet Hardening

ApplicationSet is not required by the validation workload.

The selected Helm chart does not expose a complete
ApplicationSet disable switch.

The controller is therefore configured with zero replicas,
and its ServiceAccount token automount is disabled.

A custom Helm 4 post-renderer removes its dedicated Role
and RoleBinding from the rendered manifests.

Render comparison results:

| Measurement | Result |
|---|---:|
| Original rendered resources | 42 |
| Hardened rendered resources | 40 |
| Removed resources | 2 |
| Added resources | 0 |
| Modified retained resources | 0 |

Negative authorization tests confirmed that the ApplicationSet
ServiceAccount cannot read Secrets or create Applications
in the argocd namespace.

The remaining ApplicationSet Deployment, Service and
ServiceAccount are retained. The component is inactive,
rather than completely removed from the installation.

## 9. Network Security

Default-deny policies are applied to both GitOps namespaces.

Explicit NetworkPolicies permit the required control-plane
communications:

| Source | Destination | Port |
|---|---|---:|
| Application Controller | Repository Server | TCP 8081 |
| API Server | Repository Server | TCP 8081 |
| Application Controller | Redis | TCP 6379 |
| API Server | Redis | TCP 6379 |
| Repository Server | Redis | TCP 6379 |
| Repository Server | GitHub | TCP 22 |
| Authorized components | Kubernetes API | HTTPS |
| Authorized components | CoreDNS | TCP/UDP 53 |
| Prometheus | Application Controller | TCP 8082 |
| Prometheus | API Server | TCP 8083 |
| Prometheus | Repository Server | TCP 8084 |

Kubernetes API addresses are discovered dynamically.

GitHub SSH destination ranges are generated using the
GitHub metadata API rather than a single static IP address.

This approach resolved observed connectivity failures caused
by changes in GitHub endpoint addresses.

The GitHub policy remains IP-based. It does not provide
domain-level filtering or a guarantee that future address
changes will be covered without regeneration.

## 10. Container Security

The active Argo CD containers use:

- Non-root execution.
- Read-only root filesystems.
- Disabled privilege escalation.
- Dropped Linux capabilities.
- RuntimeDefault seccomp profiles.
- Explicit CPU and memory requests and limits.
- Digest-pinned container images.

Anonymous access and the Argo CD web terminal are disabled.

The administrative API uses TLS and is accessed locally
through a Kubernetes port-forward.

The initial administrator password was rotated and the
initial password Secret was removed.

The administrator Secret required by Argo CD is retained.

## 11. Automated Application Deployment

The validation Application manages an Nginx workload
from the main branch of the private repository.

The application contains:

- An Nginx Deployment.
- A ClusterIP Service.
- An Nginx configuration ConfigMap.

The initial Deployment uses two replicas.

Automated synchronization, self-healing and pruning
are enabled.

Empty application protection prevents automated pruning
of all application resources when the desired state is empty.

The validation application is restricted to its dedicated
namespace and does not manage existing production services.

## 12. Configuration Drift and Self-Healing

A controlled drift experiment changed the Nginx Deployment
from two replicas to four before HPA integration.

Argo CD detected the discrepancy and restored the
desired replica count to two.

A controlled test at an unchanged Git revision confirmed
that the reconciliation was triggered by self-healing
rather than by a new Git commit.

The test demonstrated automatic convergence from a
manually modified state to the declared desired state.

## 13. Automated Pruning

A temporary ConfigMap was introduced through Git.

Argo CD detected the commit and created the resource.

The ConfigMap was then removed from the repository.

Automated pruning deleted the obsolete Kubernetes resource
while retaining the application workload.

The experiment validated resource lifecycle management
through Git without manual deletion of the managed ConfigMap.

## 14. Git-Based Updates and Rollback

The Nginx response was changed from version 1 to version 2
through a Git commit.

A configuration checksum annotation on the Pod template
triggered a rolling update.

Both replacement Nginx instances returned version 2.

A subsequent git revert restored the previous configuration.
Argo CD reconciled the Deployment and both instances
returned version 1 again.

The rollback was performed by updating the desired state
in Git rather than manually overriding the live Deployment.

Continuous HTTP availability was not measured throughout
this particular rollout and rollback experiment.

A permanent automated configuration checksum mechanism
remains a possible improvement.

## 15. HPA Compatibility

The validation workload is associated with an HPA:

| Parameter | Value |
|---|---|
| Minimum replicas | 2 |
| Maximum replicas | 4 |
| CPU target | 60 percent |
| Scaling metric | Nginx container CPU utilization |
| Scale-down stabilization | 120 seconds |

Argo CD ignores differences in /spec/replicas for the
validation Deployment.

RespectIgnoreDifferences=true preserves this field during
synchronization.

The HPA is managed independently from the Argo CD Application.

Load testing demonstrated automatic scaling from two to
four replicas and subsequent return to two replicas.

| Experiment | HTTP requests | Successful |
|---|---:|---:|
| Preliminary load test | 128732 | 128732 |
| Main scaling experiment | 1783379 | 1783379 |
| Git synchronization coexistence test | 1720651 | 1720651 |
| Total | 3632762 | 3632762 |

During the coexistence experiment, Argo CD synchronized a
new Git revision while the Deployment retained four replicas.

The recorded observations establish coexistence between
Git synchronization and HPA-managed replica counts.
They do not establish precise overlap between synchronization
and the entire active traffic interval.

These results describe a local laboratory workload and
must not be interpreted as production capacity benchmarks.

## 16. Prometheus Integration

Three dedicated PodMonitors collect Argo CD metrics:

- Application Controller.
- API Server.
- Repository Server.

Each endpoint is restricted to the authorized Prometheus
Pods through dedicated NetworkPolicies.

Monitoring results:

| Indicator | Result |
|---|---:|
| Argo CD monitoring targets | 3 |
| Argo CD metric names discovered | 54 |
| Total nominal Prometheus targets | 38 |
| Healthy nominal targets | 38 |
| Unhealthy targets | 0 |

The observability regression test calculates its expected
target count using the Nginx replica counts.

The remaining infrastructure target count is specific
to the laboratory topology.

A dedicated Redis exporter is not installed.

## 17. Grafana Dashboard

The GitOps Infrastructure Overview dashboard is provisioned
automatically through a Kustomize-generated ConfigMap.

Dashboard UID: irs-gitops-overview

The dashboard contains 18 panels and 19 PromQL queries.

It provides visibility into:

- Application health and synchronization.
- Argo CD monitoring availability.
- Pending Git requests.
- Orphaned resources.
- Git request rates, failures and latency.
- Application reconciliation duration and rate.
- Kubernetes API requests.
- Cluster cache age.
- Redis client requests.
- CPU and memory consumption.

All 19 PromQL queries were successfully evaluated.

Historical error counters must be distinguished from
current application or infrastructure failures.

## 18. Reproducible Installation

The installation entry point is:

    bash scripts/install-gitops.sh

The script performs:

1. Dependency and cluster preflight checks.
2. Dynamic NetworkPolicy generation.
3. Namespace configuration.
4. RBAC configuration.
5. Helm post-renderer installation.
6. Version-pinned Argo CD installation or upgrade.
7. Local cluster registration.
8. Repository credential preservation.
9. AppProject and Application configuration.
10. HPA configuration.
11. Prometheus and Grafana provisioning.
12. Workload rollout verification.

The script requires an existing Kubernetes, monitoring
and autoscaling infrastructure.

A valid repository Secret or an authorized local deploy
key must be available.

Administrator password rotation is an independent
post-installation security operation.

## 19. Idempotence Validation

The initial Helm upgrade replaced three active Argo CD
Pods while preserving the validation workload.

A subsequent installation with identical configuration
preserved all four active Argo CD Pods and both
validation Nginx Pods.

The monitored non-Helm Secret metadata remained unchanged.

The Redis initialization Job was recreated as part of
the Helm upgrade lifecycle.

A further upgrade integrated the ApplicationSet RBAC
post-renderer without replacing the active Argo CD Pods.

This demonstrates repeatable installation on the existing
laboratory cluster. A completely fresh installation has
not yet been validated.

## 20. Automated Validation

The GitOps validation entry point is:

    python3 scripts/test-gitops.py

The validation suite checks:

- Argo CD component availability.
- Application synchronization and health.
- Application workload responses.
- HPA compatibility.
- Container security configuration.
- Positive and negative RBAC permissions.
- Default AppProject restrictions.
- ApplicationSet permission removal.
- Initial administrator Secret removal.
- NetworkPolicy configuration.
- Prometheus monitoring.
- Grafana dashboard provisioning.

Validation results:

| Suite | Passed | Total |
|---|---:|---:|
| Observability | 14 | 14 |
| Logging | 20 | 20 |
| Autoscaling | 43 | 43 |
| GitOps | 61 | 61 |
| Cumulative | 138 | 138 |

These results were collected across the phase validation
runs and do not represent an exhaustive security proof.

## 21. Operational Limitations

The current architecture has the following limitations:

- Argo CD components are deployed with single replicas.
- Redis high availability is not enabled.
- The API server uses a locally trusted self-signed certificate.
- Local CLI connections bypass certificate verification.
- Redis transport encryption is not configured.
- Strict internal repository server TLS trust is not established.
- The main cluster does not encrypt Kubernetes Secrets at rest.
- GitHub egress filtering depends on published IP ranges.
- GitOps workloads are limited to an isolated validation namespace.
- Argo CD application logs are not collected by the existing
  namespace-restricted Alloy configuration.
- Dedicated Argo CD alerting rules are not configured.
- Exhaustive negative network connectivity tests remain pending.
- The installation has not been tested on a completely fresh cluster.
- The validation script does not replay destructive GitOps experiments.
- Infrastructure clock synchronization warnings remain visible.

These limitations are retained explicitly to distinguish
laboratory validation from production readiness.

## 22. Conclusion

The GitOps phase establishes a declarative application
delivery model based on Git and Argo CD.

Automated synchronization, self-healing, pruning,
Git-based rollback and HPA coexistence were demonstrated.

The control plane is protected by namespace isolation,
restricted RBAC, AppProject policies, container security
controls and explicit NetworkPolicies.

Prometheus and Grafana provide operational visibility,
while installation and validation scripts improve
reproducibility and maintainability.

The next phase introduces continuous integration with
GitHub Actions to validate infrastructure changes before
they enter the deployment workflow.
