# Network Infrastructure

## Overview

The network infrastructure exposes a replicated Nginx
deployment through Traefik and Kubernetes Gateway API.

Cloud Provider KIND provisions an Envoy load balancer,
allowing HTTP clients on macOS to access the application
without relying on kubectl port-forward.

## Components and versions

| Component | Version |
|---|---|
| Kubernetes | v1.37.0 |
| KIND | 0.33.0 |
| Helm | 4.3.3 |
| Gateway API | v1.7.0 |
| Traefik Helm chart | 43.2.0 |
| Traefik Proxy | v3.8.1 |
| Cloud Provider KIND | 0.12.0 |
| Envoy | v1.33.2 |
| Nginx | 1.28.3 |

## Architecture

    macOS HTTP client
            |
    Docker published port
            |
    Envoy TCP load balancer
            |
    Kubernetes Worker NodePorts
            |
    Traefik Service and replicas
            |
    Nginx backend endpoints

Envoy distributes TCP connections across the worker
nodes. Traefik handles HTTP routing according to the
configuration defined by Kubernetes Gateway API.

The GatewayClass identifies the controller, the Gateway
defines the listener, and the HTTPRoute associates
incoming requests with the Nginx backend service.

## Deployment configuration

| Resource | Configuration |
|---|---|
| Traefik namespace | traefik |
| Traefik replicas | 2 |
| Nginx namespace | production |
| Nginx replicas | 3 |
| GatewayClass | traefik |
| Gateway | production-gateway |
| HTTPRoute | nginx-route |
| Application hostname | nginx.production.test |
| Traefik Service type | LoadBalancer |

## Prerequisites

- A running Docker environment.
- A configured KIND cluster.
- An operational Nginx deployment and service.
- kubectl and Helm.
- Cloud Provider KIND.

## Installation

Install Cloud Provider KIND on macOS:

    brew install cloud-provider-kind

Start the provider in a separate terminal:

    sudo "$(command -v cloud-provider-kind)" \
      --gateway-channel=disabled \
      --enable-lb-port-mapping=true

The built-in Gateway API controller is disabled because
Traefik manages the Gateway API resources.

Keep the provider running during the experiment.

Apply the network configuration:

    KUBE_CONTEXT=kind-production-lab ./scripts/install-network.sh

The installation script uses explicit Gateway API and
Traefik chart versions. It checks the existing Nginx
deployment, applies the required CRDs, validates the
Helm configuration and deploys the HTTP route.

## HTTP routing validation

| Test | Observed result |
|---|---|
| GatewayClass acceptance | True |
| Gateway programming | True |
| HTTPRoute acceptance | True |
| Backend reference resolution | True |
| Valid hostname | HTTP 200 |
| Unknown hostname | HTTP 404 |
| macOS access without port-forward | Successful |

The Docker host port is assigned dynamically and may
change when the load balancer is recreated.

During the initial experiment, the HTTP port published
on macOS was 50282.

## Gateway resilience test

The experiment was performed on December 13, 2026.

HTTP requests were sent from macOS through the Envoy
load balancer while one Traefik pod was deleted.

| Metric | Observed result |
|---|---|
| Total HTTP requests | 60 |
| Successful requests | 60 |
| Failed requests | 0 |
| Observed request success rate | 100% |
| Observation period | 62 seconds |
| Desired Traefik replicas | 2 |
| Final ready replicas | 2 |
| Recovery check duration | 10 seconds |
| Deleted pod suffix | c5ppz |
| Replacement pod suffix | 7j8bh |
| Previous pod IP | 10.244.2.9 |
| Replacement pod IP | 10.244.2.10 |

### Test timeline

| Time (UTC) | Event |
|---|---|
| 11:17:57 | First HTTP request |
| 11:18:02 | Pod deletion initiated |
| 11:18:13 | Recovery verification completed |
| 11:18:59 | Last HTTP request |

All sampled HTTP requests succeeded, including those
performed during the recovery period.

Kubernetes replaced the deleted Traefik pod while the
remaining replica continued to provide HTTP access.

The script reported a recovery duration of 10 seconds.
The displayed timestamps span 11 seconds because
timestamp recording and elapsed-time measurement occur
at separate points in the script.

### Reproducing the experiment

    KUBE_CONTEXT=kind-production-lab ./scripts/test-gateway-resilience.sh

The current script requires an explicit Kubernetes context.
It compares Kubernetes and KIND node names, discovers the
corresponding Envoy container and verifies the consistency
of its address with the Kubernetes LoadBalancer Service.

The script checks that published ports are restricted
to the administrative port on host loopback interfaces.

HTTP requests originate from a hardened temporary client
connected to the KIND Docker network. During the test,
one Traefik pod is deleted and deployment recovery is
measured.

Earlier experiments used a different port publication
configuration. Their results are retained as historical
measurements.

## Security considerations

The current infrastructure is intended for a local
laboratory environment.

The following security improvements were identified
during the original network validation:

- Restrict access to the Envoy administration port.
- Limit exposure of Docker published ports.
- Configure TLS termination.
- Restrict cross-namespace route attachment.
- Address Traefik HTTP header alias handling warnings.

Host-side administrative port exposure and application
port publication were subsequently restricted.

The remaining TLS, route attachment and HTTP header
handling requirements must still be addressed.

See loadbalancer-security.md for the updated configuration
and its limitations.

The infrastructure should not be exposed to untrusted
networks without further security validation.

## Experimental limitations

The tests use approximately one-second request intervals.
Short interruptions between requests may remain undetected.

The recovery measurement includes pod termination and
deployment rollout verification.

All Kubernetes nodes run on the same physical host.

The experiment validates pod-level resilience but does
not establish worker-level, load-balancer-level or
physical-host fault tolerance.

## References

- https://kind.sigs.k8s.io/
- https://kubernetes.io/docs/
- https://gateway-api.sigs.k8s.io/
- https://doc.traefik.io/traefik/
- https://helm.sh/docs/
- https://kubernetes-sigs.github.io/cloud-provider-kind/
- https://www.envoyproxy.io/docs/

## Automated deployment validation

The network installation script was successfully rerun
on the existing Kubernetes cluster on December 13, 2026.

The operation preserved the network configuration,
including the existing load balancer address and
published HTTP port.

Helm reported revision 6 with a deployed status.
The GatewayClass, Gateway and HTTPRoute remained valid.

A second gateway resilience test was performed after
the configuration was reapplied.

| Metric | First test | Second test |
|---|---|---|
| Successful requests | 60/60 | 60/60 |
| Failed requests | 0 | 0 |
| Recovery check duration | 10 s | 11 s |
| Final ready replicas | 2/2 | 2/2 |

Across both experiments, all 120 sampled HTTP requests
succeeded. The mean recovery check duration was 10.5 seconds.

These results demonstrate successful configuration
reapplication on the existing cluster. Installation
on a newly created cluster has not yet been validated.

## Security Architecture Update

The original host-level HTTP and HTTPS port publications
were removed during the infrastructure security stage.

Cloud Provider KIND now operates with application port
mapping disabled.

Local application access is provided through an explicitly
loopback-bound Kubernetes port-forward.

Complete load balancer resilience experiments are performed
from a restricted Docker client connected to the KIND network.

The original port mapping configuration documented above
is retained for historical reference and is no longer
the recommended startup configuration.

The updated startup procedure is available through:

    ALLOW_SHARED_CLOUD_PROVIDER=true ./scripts/start-cloud-provider.sh

The updated resilience test is available through:

    KUBE_CONTEXT=kind-production-lab ./scripts/test-gateway-resilience.sh

For the complete security configuration, experimental
results, and known limitations, see
[Load Balancer Security and Resilience](loadbalancer-security.md).
