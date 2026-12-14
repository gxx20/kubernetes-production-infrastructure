# Load Balancer Security and Resilience

## 1. Overview

This document describes the security improvements applied to
the Kubernetes load balancer infrastructure and the experiments
performed to validate network connectivity, application
availability, and data persistence.

The laboratory uses a three-node KIND cluster, Traefik Gateway API,
Cloud Provider KIND, Envoy, and a replicated Nginx deployment.

The primary objective is to reduce unnecessary network exposure
without compromising the functionality of the laboratory.

## 2. Initial Security Findings

The initial configuration exposed the Envoy HTTP, HTTPS, and
administrative ports through Docker Desktop.

These ports were published on wildcard host addresses, potentially
making them reachable through external network interfaces.

The macOS application firewall was also disabled during the
initial security audit.

The Envoy administrative interface represented a particular
concern because it provides access to operational information
and administrative functions.

## 3. Host-Level Security Improvements

The following measures were implemented:

- Enabled the macOS application firewall.
- Configured Docker Desktop for local-only port binding.
- Disabled Cloud Provider KIND application port mapping.
- Disabled its default ingress controller.
- Disabled its integrated Gateway API management.
- Retained Traefik as the Gateway API controller.

Cloud Provider KIND is started with:

    sudo "$(command -v cloud-provider-kind)" \
        --gateway-channel=disabled \
        --enable-default-ingress=false \
        --enable-lb-port-mapping=false

The startup command is also available through:

    ALLOW_SHARED_CLOUD_PROVIDER=true ./scripts/start-cloud-provider.sh

The startup script checks the required dependencies, discovers
local KIND clusters and requires explicit authorization before
launching the shared controller. It does not restrict the
controller to a single Kubernetes context.

Its syntax has been validated. A complete execution of the
wrapper script remains pending.

## 4. Administrative Port Restrictions

After applying the Docker Desktop configuration, the Envoy
administrative port was published exclusively on IPv4 and IPv6
loopback addresses.

Observed bindings:

    10000/tcp -> 127.0.0.1:55002
    10000/tcp -> [::1]:55002

The assigned host port is dynamic and may change when Envoy
is recreated.

Socket inspection using lsof confirmed loopback-only listeners
during the initial security validation.

The Envoy readiness endpoint also returned:

    LIVE

HTTP and HTTPS application ports are no longer published
directly on the macOS host.

## 5. Application Access Architecture

Three separate network paths are supported.

### 5.1 Local Application Access

Local application access is provided through an explicitly
loopback-bound Kubernetes port-forward.

    kubectl --context kind-production-lab \
        -n traefik port-forward \
        --address 127.0.0.1 \
        service/traefik 8081:80

The application can then be accessed with:

    curl -i --noproxy '*' \
        --resolve nginx.production.test:8081:127.0.0.1 \
        http://nginx.production.test:8081/

Network path:

    macOS client
        -> Kubernetes port-forward
        -> Traefik pod
        -> Nginx backend

The HTTP request returned 200 OK.

This access method bypasses Envoy and does not provide the same
availability characteristics as the load balancer.

### 5.2 Load Balancer Access

A temporary Docker client connected to the KIND network can
access Envoy directly without publishing application ports
on the macOS host.

Network path:

    Docker test client
        -> Envoy
        -> Traefik
        -> Nginx backend

This approach preserves the complete load balancer path
for resilience experiments.

An HTTP request through this path returned 200 OK.

### 5.3 Internal Kubernetes Access

The network diagnostic pod accesses the Nginx ClusterIP service
through its internal Kubernetes DNS name.

Network path:

    Network diagnostic pod
        -> Kubernetes Service
        -> Nginx backend

This path was successfully revalidated after replacing the
diagnostic pod.

## 6. Hardened Diagnostic Pod

The network diagnostic pod is defined in:

    manifests/network/network-client.yaml

The security configuration includes:

- Non-root execution using UID and GID 10001.
- Disabled automatic ServiceAccount token mounting.
- Disabled privilege escalation.
- Read-only root filesystem.
- Removal of all Linux capabilities.
- RuntimeDefault seccomp profile.
- CPU and memory requests and limits.

Runtime validation confirmed the expected non-root identity,
the absence of the automatically mounted ServiceAccount token,
and successful HTTP communication with Nginx.

Additional runtime security checks will be performed during
the workload hardening stage.

## 7. Automated Resilience Testing

The gateway resilience script is located at:

    scripts/test-gateway-resilience.sh

The updated script performs the following operations:

1. Checks the availability of the Traefik deployment.
2. Discovers the Envoy load balancer container.
3. Validates Docker port bindings against an explicit allowlist.
4. Starts a restricted temporary Docker client.
5. Generates 60 sequential HTTP requests.
6. Deletes one Traefik pod during the experiment.
7. Measures the deployment recovery duration.
8. Validates HTTP responses and Nginx page content.
9. Confirms the availability of both Traefik replicas.
10. Removes temporary testing resources.

The Docker client runs without root privileges, Linux
capabilities, or permission to acquire additional privileges.
Its root filesystem is read-only.

## 8. Experimental Results

All experiments were performed on December 13, 2026.

| Test | Architecture | Successful requests | Failed requests | Recovery |
| --- | --- | ---: | ---: | ---: |
| 1 | Original port mapping | 60/60 | 0 | 10 s |
| 2 | Original port mapping | 60/60 | 0 | 11 s |
| 3 | Restricted port mapping | 60/60 | 0 | 11 s |
| 4 | Strict port validation | 60/60 | 0 | 11 s |

Combined observations:

- Total HTTP requests: 240.
- Successful requests: 240.
- Failed requests: 0.
- Observed success rate: 100%.
- Mean recovery duration: 10.75 seconds.

The original and secured architectures use different client
locations. Their results are therefore not strictly equivalent.

### 8.1 Final Validation Timeline

The final experiment produced the following UTC timestamps:

| Event | Timestamp |
| --- | --- |
| First HTTP request | 16:16:45 |
| Traefik pod deletion | 16:16:50 |
| Deployment recovery | 16:17:01 |
| Final HTTP request | 16:17:45 |

All sampled HTTP requests succeeded during the experiment.

Both Traefik replicas were available at the end of the test.

## 9. Storage and Cluster Non-Regression

After restarting Docker Desktop, the three Kubernetes nodes
returned to the Ready state.

All three persistent volume claims remained Bound to their
original persistent volumes.

SHA-256 verification confirmed that the three reference files
retained their original contents.

The Nginx deployment and both storage workloads remained
functional.

## 10. Limitations

The security configuration depends on the Docker Desktop
port binding settings applied on the host.

Enabling Cloud Provider KIND application port mapping caused
a Docker container creation failure with exit status 125.
The exact underlying Docker error was not captured.

Direct access to the Docker bridge load balancer address from
macOS resulted in a connection timeout.

The Envoy administrative interface may remain reachable
from the internal Docker network.

Remote access restrictions have not been independently
tested from another physical device.

The resilience experiments evaluate sampled HTTP requests
during the replacement of individual Traefik pods.

They do not establish guaranteed availability, resilience
against physical host failures, or protection against all
network attack scenarios.

## 11. Conclusion

The revised architecture reduces unnecessary host-level
network exposure while preserving application connectivity
and the complete load balancer testing path.

The secured configuration successfully handled 120 sampled
HTTP requests across two resilience experiments without
observed request failures.

These results establish a validated foundation for further
Kubernetes workload security improvements, including
ServiceAccounts, RBAC, Pod Security, and NetworkPolicies.
