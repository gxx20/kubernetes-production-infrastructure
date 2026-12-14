# Pod Security Admission

## 1. Overview

Pod Security Admission (PSA) provides preventive
security controls during Pod admission.

The application workloads already use dedicated
ServiceAccounts, restricted RBAC permissions and
hardened security contexts.

PSA complements these controls by rejecting new Pods
that violate the configured Pod Security Standards.

The objective is to prevent insecure workload
configurations from being introduced into the
production namespace.

## 2. Security architecture

The infrastructure combines several complementary
security mechanisms:

- Authentication establishes the requesting identity.
- RBAC determines whether the requested operation
  is authorized.
- Pod Security Admission evaluates Pod configurations
  against namespace security policies.
- SecurityContext defines runtime security settings.

These mechanisms address different aspects of
workload security.

## 3. Pod Security Standards

Kubernetes defines three policy levels.

| Level | Purpose |
|---|---|
| Privileged | Minimal security restrictions |
| Baseline | Prevent common unsafe configurations |
| Restricted | Apply stronger workload restrictions |

The production namespace uses the Restricted policy.

The policy version is explicitly pinned to v1.37,
matching the Kubernetes version used in this laboratory.

Version pinning prevents policy requirements from
changing automatically during future Kubernetes upgrades.

## 4. Admission modes

| Mode | Behavior |
|---|---|
| Enforce | Reject non-compliant Pods |
| Warn | Return warnings for policy violations |
| Audit | Annotate audit events for policy violations |

Warn and Audit were configured before Enforce.

This progressive rollout allowed the workload
configurations to be evaluated before introducing
mandatory admission restrictions.

The namespace configuration is maintained in:

    manifests/namespace.yaml

All three modes use the Restricted policy and
the v1.37 policy version.

## 5. Policy scope

The explicit Restricted policy applies to the
production namespace.

System namespaces, Traefik and the local-path storage
provisioner were not included in this policy rollout.

Infrastructure components may require permissions or
configuration settings that differ from application
workloads.

Their compatibility with additional admission policies
requires a separate assessment.

## 6. Initial compatibility assessment

A server-side dry run was used to evaluate the
Restricted policy against the existing production Pods.

The simulation completed without warnings.

The production namespace was not modified during
this initial assessment.

The application manifests and existing storage
overlay were subsequently evaluated using
server-side dry runs.

No Pod Security warnings were reported.

## 7. Isolated admission validation

A temporary namespace named psa-validation was
created for experimental admission tests.

The namespace used Restricted v1.37 for Enforce,
Warn and Audit.

### 7.1 Compliant workload

The following reusable manifest was created:

    security/psa-compliant-test.yaml

The Pod was accepted and successfully started.

Runtime inspection confirmed the following properties.

| Property | Observed value |
|---|---|
| User ID | 10001 |
| Group ID | 10001 |
| Inherited capabilities | 0 |
| Permitted capabilities | 0 |
| Effective capabilities | 0 |
| Bounding capabilities | 0 |
| Ambient capabilities | 0 |
| NoNewPrivs | 1 |
| Seccomp | 2 |

The Pod reached the Ready condition without restarting.

### 7.2 Non-compliant workloads

Seven negative admission scenarios were evaluated.

| Scenario | Expected result |
|---|---|
| Missing security configuration | Rejected |
| Privileged container | Rejected |
| Root user | Rejected |
| Privilege escalation | Rejected |
| Additional Linux capabilities | Rejected |
| Unconfined Seccomp | Rejected |
| Host network access | Rejected |

All seven scenarios were rejected by PSA.

The privileged-container test initially contained
an incompatible combination of security settings.

The test was corrected by allowing privilege
escalation in the simulated privileged configuration.

The corrected request was rejected explicitly by
Pod Security Admission.

All insecure requests used server-side dry runs.
No non-compliant test Pod was created.

### 7.3 Warning mode

The Enforce policy was temporarily relaxed within
the isolated validation namespace.

The Warn policy remained Restricted.

A non-compliant request returned a Pod Security
warning without being blocked.

The request completed successfully as a server-side
dry run.

Restricted enforcement was restored immediately
after the experiment.

## 8. Production policy rollout

Warn and Audit were enabled in production first.

A non-compliant dry-run request generated the
expected warning and returned exit status 0.

Following compatibility validation, Restricted
enforcement was enabled.

The same request was subsequently rejected with
a Forbidden response and exit status 1.

A compliant Pod request remained admissible.

Resource identities were captured before and after
the policy rollout.

All seven application Pod identities and all three
PVC identities remained unchanged.

## 9. Workload recovery validation

Application recovery was tested after Restricted
enforcement became active.

| Workload | Operation | Observed duration |
|---|---|---:|
| Nginx | Pod replacement | 7 seconds |
| Storage Deployment | Pod replacement | 30 seconds |
| StatefulSet | Pod replacement | 37 seconds |
| StatefulSet | Scale-up from one to two replicas | 6 seconds |

All four replacement Pods were successfully admitted
under the Restricted policy.

The Nginx continuity campaign completed with
40 successful HTTP requests and no failed requests.

The storage persistence campaign passed all three
scenarios and all seven HTTP checks.

Existing PVC identities and application data were
preserved during the storage operations.

## 10. Post-rollout regression validation

The existing security and infrastructure validation
scripts were executed after workload recovery.

| Validation | Result |
|---|---:|
| Runtime SecurityContext checks | 115/115 |
| RBAC least privilege checks | 48/48 |
| Historical file integrity checks | 3/3 |
| Application Pods Ready | 7/7 |
| Application PVCs Bound | 3/3 |
| Envoy HTTP routing | 200 OK |

No Warning events were present in the production
namespace when the final event query was executed.

The three historical files retained their original
SHA-256 hashes.

## 11. Automated admission validation

The following script provides repeatable admission
and policy validation:

    scripts/test-psa.sh

The script requires an explicit Kubernetes context.

The target namespace defaults to production and
can be overridden through KUBE_NAMESPACE.

The script performs 15 checks:

- Six namespace policy label checks.
- One compliant Pod admission check.
- Seven non-compliant Pod rejection checks.
- One Pod and PVC identity preservation check.

Negative admission tests verify the return code,
the Forbidden response, the expected Restricted
policy and the relevant violation message.

This prevents unrelated execution errors from
being incorrectly classified as security test passes.

The script uses server-side dry runs and does not
modify namespace policies or create test workloads.

### Execution

    KUBE_CONTEXT=kind-production-lab ./scripts/test-psa.sh

An alternative namespace can be selected explicitly.

    KUBE_CONTEXT=kind-production-lab \
    KUBE_NAMESPACE=psa-validation \
    ./scripts/test-psa.sh

The alternative namespace must already exist and
have the expected security policy.

### Automated results

| Namespace | Passed checks | Failed checks |
|---|---:|---:|
| production | 15 | 0 |
| psa-validation | 15 | 0 |
| Total | 30 | 0 |

Four additional failure scenarios were evaluated.

| Invalid invocation | Observed exit status |
|---|---:|
| Missing context | 1 |
| Nonexistent context | 1 |
| Nonexistent namespace | 1 |
| Missing expected security policy | 1 |

All four failure scenarios were detected correctly.

## 12. Validation environment cleanup

The temporary psa-validation namespace was deleted
after completing the manual and automated tests.

Production Pod and PVC identities were captured
before and after the cleanup operation.

| Resource | Preserved identities |
|---|---:|
| Application Pods | 7/7 |
| Application PVCs | 3/3 |
| Total | 10/10 |

The resource comparison returned exit status 0.

All seven application Pods remained Ready, and
all three persistent volume claims remained Bound.

The six production Pod Security Admission labels
remained unchanged.

The validation environment was removed successfully
on December 14, 2026.

## 13. Limitations

Restricted Pod Security Standards do not cover every
application security requirement.

Read-only root filesystems and disabled automatic
ServiceAccount token mounting remain enforced through
workload manifests and runtime validation scripts.

The admission validation script checks the configured
Warn and Audit labels but does not independently
exercise both modes.

Warning behavior was validated manually.

Audit event collection and retention have not been
validated. The presence of Audit labels alone does
not demonstrate operational audit logging.

PSA does not provide network isolation, image
vulnerability scanning or protection against every
possible runtime security threat.

Recovery results describe the tested local Kubernetes
environment and should not be interpreted as guarantees
for arbitrary production failures.

## 14. References

- https://kubernetes.io/docs/concepts/security/pod-security-admission/
- https://kubernetes.io/docs/concepts/security/pod-security-standards/
- https://kubernetes.io/docs/tasks/configure-pod-container/enforce-standards-namespace-labels/
