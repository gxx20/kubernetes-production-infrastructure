# Initial Kubernetes Security Audit

## Overview

The initial security audit was conducted on
December 13, 2026, before implementing additional
security controls in the Kubernetes infrastructure.

The objective was to establish a security baseline
and identify improvements based on the principle
of least privilege and defense in depth.

## Cluster environment

| Component | Configuration |
|---|---|
| Cluster | production-lab |
| Kubernetes | v1.37.0 |
| Control plane nodes | 1 |
| Worker nodes | 2 |
| Networking | Kindnet |
| Gateway controller | Traefik v3.8.1 |
| External load balancer | Envoy v1.33.2 |
| Application namespace | production |

## Administrative identity

The Kubernetes client uses the kubernetes-admin
identity.

The administrative authorization check confirmed
extensive permissions across the cluster.

The current administrative access is suitable for
laboratory management but should be separated from
application and operational identities.

## Application identities

All seven pods in the production namespace use
the default ServiceAccount.

| Workload | Pods | ServiceAccount |
|---|---|---|
| Nginx | 3 | default |
| Storage application | 1 | default |
| StatefulSet | 2 | default |
| Network client | 1 | default |

No dedicated application ServiceAccounts were
configured at the time of the audit.

## ServiceAccount token exposure

The Nginx container contained the following
automatically mounted authentication files:

- ca.crt
- namespace
- token

The application does not require access to the
Kubernetes API.

Automatic token mounting therefore introduces
unnecessary credential exposure.

The planned remediation is to assign dedicated
ServiceAccounts and disable automatic token
mounting for workloads that do not require it.

## RBAC assessment

The default ServiceAccount was evaluated using
Kubernetes authorization checks.

| Permission | Observed result |
|---|---|
| Get secrets | Denied |
| List secrets | Denied |
| Delete pods | Denied |
| List pods | Denied |

All four sensitive operations were denied.

The account retained standard API discovery and
self-authorization review permissions.

These results apply to the tested operations and
do not constitute an exhaustive authorization audit.

Existing system controllers retain their required
RBAC configuration.

## Container security assessment

The audited application pods did not explicitly
configure the inspected security context fields.

Root execution was confirmed using the id command
in the following workloads:

| Workload | Observed UID |
|---|---|
| Nginx | 0 |
| Storage application | 0 |
| StatefulSet pod 0 | 0 |

The following controls are planned:

- Non-root execution.
- Restricted Linux capabilities.
- Disabled privilege escalation.
- RuntimeDefault seccomp profile.
- Read-only root filesystems where compatible.
- Appropriate persistent volume permissions.

## Pod Security Standards

None of the seven observed namespaces contained
explicit Pod Security Standards labels.

The planned implementation will progressively
introduce audit, warn and enforce configurations.

Existing workloads will be evaluated before
restrictive admission policies are enforced.

The absence of namespace labels does not exclude
cluster-level admission configuration.

## Network security assessment

The cluster uses Kindnet with the following image:

    kindest/kindnetd:v20260820-69b56db7

All three Kindnet instances were available.

The worker node contained the following CNI
configuration file:

    /etc/cni/net.d/10-kindnet.conflist

No Kubernetes NetworkPolicies were present.

Network policy enforcement must be validated
experimentally before relying on network isolation.

## External network exposure

The following Docker port mappings were observed.

| Component | Host port | Container port | Bind address |
|---|---|---|---|
| Kubernetes API | 49645 | 6443 | 127.0.0.1 |
| Envoy HTTP | 50282 | 80 | 0.0.0.0 |
| Envoy HTTPS | 50281 | 443 | 0.0.0.0 |
| Envoy administration | 50280 | 10000 | 0.0.0.0 and :: |

The Kubernetes API was restricted to the host
loopback interface.

The Envoy administration port was published
on all IPv4 and IPv6 host interfaces.

This configuration requires remediation before
the laboratory is exposed to untrusted networks.

Actual remote reachability depends on host firewall
rules and network configuration.

The presence of an HTTPS port mapping does not
establish that TLS termination is configured.

## Risk assessment

| Finding | Remediation priority |
|---|---|
| Published Envoy administration port | Very high |
| Root container execution | High |
| Missing explicit container hardening | High |
| Unencrypted external HTTP traffic | High |
| Missing network segmentation | High |
| Unnecessary API token mounting | Medium |
| Shared application ServiceAccount | Medium |
| Missing namespace Pod Security labels | Medium |
| Extensive administrative permissions | Medium |

The priorities are specific to the laboratory
environment and are not formal CVSS scores.

## Remediation roadmap

1. Restrict external load balancer exposure.
2. Create dedicated application ServiceAccounts.
3. Disable unnecessary API token mounting.
4. Implement least-privilege RBAC configurations.
5. Harden container security contexts.
6. Apply Pod Security Standards.
7. Validate network policy enforcement.
8. Implement network segmentation.
9. Improve sensitive data management.
10. Configure TLS termination.
11. Automate security validation.
12. Compare the final security posture with
    this initial baseline.

## Audit limitations

The assessment was based on configuration
inspection and selected authorization checks.

It did not include exhaustive penetration testing,
container image vulnerability scanning or a
complete evaluation of cluster authorization rules.

No credentials or authentication token contents
were collected for this report.

## References

- https://kubernetes.io/docs/concepts/security/security-checklist/
- https://kubernetes.io/docs/concepts/security/service-accounts/
- https://kubernetes.io/docs/reference/access-authn-authz/rbac/
- https://kubernetes.io/docs/concepts/security/pod-security-standards/
- https://kubernetes.io/docs/concepts/services-networking/network-policies/
- https://github.com/kubernetes-sigs/cloud-provider-kind
