# Workload Identity and RBAC

## 1. Overview

This document describes the workload identity and authorization
model implemented in the production namespace.

The objective is to reduce unnecessary access to the Kubernetes
API by separating application identities, disabling automatic
ServiceAccount token mounting, and validating effective
permissions through automated security tests.

## 2. Initial Security Findings

During the initial security audit, all application workloads
used the default ServiceAccount.

Automatic token mounting had not been explicitly disabled
for the original application workloads.

Although the default ServiceAccount did not hold the sensitive
permissions examined during the audit, sharing a single identity
made workload identification and future authorization management
less granular.

## 3. Dedicated ServiceAccounts

Four dedicated ServiceAccounts were created in:

    security/serviceaccounts.yaml

| ServiceAccount | Workload | Pods |
| --- | --- | ---: |
| nginx-sa | Nginx deployment | 3 |
| storage-sa | Storage deployment | 1 |
| stateful-sa | Storage StatefulSet | 2 |
| diagnostic-sa | Network diagnostic pod | 1 |

All four ServiceAccounts explicitly disable automatic
API token mounting.

The default ServiceAccount remains unchanged.

## 4. Workload Configuration

The following manifests were updated:

- manifests/deployment.yaml
- manifests/storage/base/deployment.yaml
- manifests/storage/base/statefulset.yaml
- manifests/network/network-client.yaml

Each workload specifies its dedicated ServiceAccount using
the serviceAccountName field.

Automatic token mounting is also explicitly disabled at
the pod specification level.

Example:

    serviceAccountName: nginx-sa
    automountServiceAccountToken: false

The pod-level configuration takes precedence over the
ServiceAccount-level setting.

The application workloads do not require direct access
to the Kubernetes API for their current functions.

No additional RBAC permissions were therefore granted.

## 5. Workload Redeployment

The Nginx deployment was updated through its rolling update
strategy.

The storage deployment was updated using its existing
Recreate strategy.

The StatefulSet retained its ordered rolling update strategy,
stable pod identities, and persistent volume claims.

The standalone network diagnostic pod was recreated because
its ServiceAccount identity cannot be modified in place.

No persistent volume claims were deleted.

## 6. Identity and Token Validation

All seven application pods were successfully redeployed.

Runtime validation confirmed that:

- All seven pods used their expected ServiceAccounts.
- No application pod used the default ServiceAccount.
- Automatic token mounting was disabled for all seven pods.
- No token was present at the standard ServiceAccount
  token mount path.

The verification was performed using kubectl exec without
displaying any authentication credentials.

## 7. RBAC Least Privilege Model

Kubernetes RBAC controls the operations that authenticated
identities can perform against the Kubernetes API.

The application ServiceAccounts receive no additional
Role or ClusterRole permissions through this configuration.

Existing Kubernetes system permissions are not modified.

Effective permissions are evaluated using ServiceAccount
impersonation, including the following groups:

- system:serviceaccounts
- system:serviceaccounts:production
- system:authenticated

Including group membership provides a more representative
evaluation of effective ServiceAccount permissions.

## 8. Automated RBAC Validation

The automated validation script is located at:

    scripts/test-rbac.sh

Run the validation with:

    KUBE_CONTEXT=kind-production-lab ./scripts/test-rbac.sh

The script checks twelve sensitive operations for each
of the four dedicated ServiceAccounts.

| Verb | Resource | Expected result |
| --- | --- | --- |
| get | secrets | Denied |
| list | secrets | Denied |
| get | pods | Denied |
| list | pods | Denied |
| create | pods | Denied |
| delete | pods | Denied |
| create | pods/exec | Denied |
| update | deployments.apps | Denied |
| patch | deployments.apps | Denied |
| create | rolebindings | Denied |
| create | serviceaccounts/token | Denied |
| list | nodes | Denied |

The script distinguishes expected authorization denials
from unexpected permissions and execution errors.

A communication or execution failure is not considered
a successful security check.

## 9. Experimental Results

The validation was performed on December 13, 2026.

| ServiceAccount | Passed | Failed | Errors |
| --- | ---: | ---: | ---: |
| nginx-sa | 12 | 0 | 0 |
| storage-sa | 12 | 0 | 0 |
| stateful-sa | 12 | 0 | 0 |
| diagnostic-sa | 12 | 0 | 0 |
| Total | 48 | 0 | 0 |

All selected sensitive operations were denied.

The RBAC validation script completed successfully.

Kubernetes reported an informational warning when checking
node permissions because nodes are cluster-scoped resources.

This warning did not affect the authorization results.

## 10. Network Non-Regression

Application communication was revalidated after the
identity configuration changes.

| Network path | Result |
| --- | --- |
| Diagnostic pod to Nginx Service | HTTP 200 |
| Diagnostic pod to stateful-app-0 | Successful |
| Diagnostic pod to stateful-app-1 | Successful |
| Docker client through Envoy and Traefik | HTTP 200 |

Both StatefulSet replicas returned their expected
persistent content.

The external load balancer path remained functional
without publishing application ports on the macOS host.

## 11. Storage Non-Regression

All three persistent volume claims remained Bound to
their original persistent volumes.

SHA-256 verification confirmed that the reference files
retained their original contents.

| Workload | Reference file | Result |
| --- | --- | --- |
| storage-app | /data/test.txt | Unchanged |
| stateful-app-0 | /data/index.html | Unchanged |
| stateful-app-1 | /data/index.html | Unchanged |

The identity changes did not affect the integrity of
the tested persistent data.

## 12. Deployment Order

For a fresh deployment, create the production namespace
before applying the ServiceAccount manifest.

The dedicated ServiceAccounts must exist before deploying
the application workloads that reference them.

Recommended order:

1. Create the production namespace.
2. Apply security/serviceaccounts.yaml.
3. Create the required storage and network resources.
4. Deploy the application workloads.
5. Wait for workload readiness.
6. Execute the RBAC validation script.
7. Validate application communication and persistent data.

## 13. Limitations

The authorization tests cover a selected set of sensitive
operations rather than every possible Kubernetes API action.

ServiceAccounts may retain standard permissions associated
with API discovery and self-authorization checks.

Disabling automatic token mounting does not prevent an
authorized administrator from explicitly requesting a token.

The validation does not establish protection against all
container compromise, privilege escalation, or network
attack scenarios.

Additional controls are required at the container,
namespace, and network levels.

## 14. Conclusion

Dedicated ServiceAccounts provide distinct identities
for the four application workload types.

Disabling automatic token mounting reduces unnecessary
credential exposure.

All 48 selected RBAC authorization checks passed, and
application communication and persistent data integrity
were preserved.

This configuration provides a foundation for subsequent
workload hardening, Pod Security Admission, and network
segmentation.
