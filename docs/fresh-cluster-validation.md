# Fresh Cluster Validation

## Objective

The original Kubernetes infrastructure was developed
through successive configuration and validation steps.

A second KIND cluster was created to determine whether
the application, storage and network infrastructure
could be reconstructed using the repository manifests
and automation scripts.

## Test environment

Validation date: December 14, 2026.

| Property | Original cluster | Validation cluster |
|---|---|---|
| KIND name | production-lab | validation-lab |
| Kubernetes context | kind-production-lab | kind-validation-lab |
| Control plane nodes | 1 | 1 |
| Worker nodes | 2 | 0 |
| Kubernetes version | v1.37.0 | v1.37.0 |
| Application pods | 7 | 7 |
| Traefik replicas | 2 | 2 |
| Application PVCs | 3 | 3 |
| Application StorageClass | standard | secure-local |

Both clusters operated on the same Docker Desktop
installation and shared the KIND Docker network.

## Reproduction procedure

### Cluster creation

    kind create cluster --name validation-lab --image kindest/node:v1.37.0 --wait 180s

### Secure storage installation

    KUBE_CONTEXT=kind-validation-lab ./scripts/install-secure-storage.sh

### Application namespace and identities

    kubectl --context kind-validation-lab apply -f manifests/namespace.yaml

    kubectl --context kind-validation-lab apply -f security/serviceaccounts.yaml

### Nginx and network diagnostic deployment

    kubectl --context kind-validation-lab apply -f manifests/nginx-configmap.yaml -f manifests/deployment.yaml -f manifests/service.yaml -f manifests/network/network-client.yaml

### Persistent storage workloads

    kubectl --context kind-validation-lab apply -k manifests/storage/overlays/secure

### Network infrastructure

Docker Desktop must be configured to restrict
published ports to local interfaces.

Start the shared cloud provider in a separate terminal:

    ALLOW_SHARED_CLOUD_PROVIDER=true ./scripts/start-cloud-provider.sh

Keep the process running during the network tests.

Install the network configuration:

    KUBE_CONTEXT=kind-validation-lab ./scripts/install-network.sh

The installation uses Gateway API v1.7.0 and
Traefik Helm chart 43.2.0, with Traefik v3.8.1.

## Explicit cluster targeting

During validation, several scripts were found to
contain a hardcoded production context.

This could result in commands being executed
against the original cluster instead of the
intended validation environment.

The storage persistence and RBAC tests exposed
this configuration defect.

The affected scripts were corrected and the tests
were repeated on the intended cluster.

Nine scripts now require an explicit KUBE_CONTEXT
environment variable.

The HTTP continuity script also forwards the
selected context to the pod recovery script.

The Gateway resilience script compares Kubernetes
and KIND node names and selects the corresponding
Docker LoadBalancer using its cluster-specific label.

It also checks that the Kubernetes Service address
matches the Docker LoadBalancer address.

The shared cloud provider requires a separate
explicit authorization variable because its
scope is not restricted to one Kubernetes context.

## LoadBalancer reconciliation

After the original cloud provider process stopped,
the original Envoy container disappeared.

The Service retained its previous external address
of 172.19.0.2.

Docker subsequently assigned that address to the
validation control plane node.

Restarting Cloud Provider KIND reconciled the
original Service with a recreated Envoy container.

The original Service received address 172.19.0.6,
which matched the new Docker container address.

An HTTP request through the recreated LoadBalancer
returned status 200 and the expected Nginx page.

The validation cluster later received a separate
LoadBalancer at address 172.19.0.7.

Both Envoy containers exposed only their
administrative port on host loopback interfaces.

Application HTTP and HTTPS ports were not
published on the Docker host.

## Automated validation

The application and storage tests were executed
against the explicit validation context:

    KUBE_CONTEXT=kind-validation-lab ./scripts/test-security-context.sh

    KUBE_CONTEXT=kind-validation-lab ./scripts/test-rbac.sh

    KUBE_CONTEXT=kind-validation-lab ./scripts/test-storage-persistence.sh

    KUBE_CONTEXT=kind-validation-lab ./scripts/test-secure-storage.sh

    KUBE_CONTEXT=kind-validation-lab ./scripts/test-http-continuity.sh

    KUBE_CONTEXT=kind-validation-lab ./scripts/test-gateway-resilience.sh

The recovery and persistence tests intentionally
replace application pods. They must be executed
only against an authorized test environment.

## Validation results

| Validation | Result |
|---|---|
| Fresh storage installation | Passed |
| Repeated storage installation | No configuration changes |
| Secure application volume provisioning | 3/3 |
| Application runtime security | 115/115 per successful campaign |
| RBAC least privilege | 48/48 |
| Application storage persistence | 3/3 scenarios |
| Persistence HTTP requests | 7/7 |
| Secure volume lifecycle | 7/7 per campaign |
| Fresh network installation | Passed |
| GatewayClass Accepted | True |
| Gateway Programmed | True |
| HTTPRoute Accepted | True |
| HTTPRoute ResolvedRefs | True |
| Valid HTTP hostname | 200 OK |
| Unknown HTTP hostname | 404 Not Found |
| Nginx HTTP continuity | 40/40 |
| Gateway HTTP resilience | 60/60 |

A Helm warning concerning x-kubernetes-list-type
and server-side apply was observed during the
fresh network installation. The installation
completed successfully despite the warning.
Its underlying cause was not investigated further.

## Recovery measurements

| Scenario | Observed duration |
|---|---:|
| Nginx pod recovery | 7 s |
| Traefik pod recovery | 11 s |
| Storage deployment recovery | 31 s |
| StatefulSet pod replacement | 36 s |
| StatefulSet scale-up | 6 s |

The HTTP continuity and Gateway resilience
campaigns recorded no failed requests.

These measurements describe the observed
recovery checks rather than guaranteed service
interruption durations.

## Original cluster protection

Resource identities were captured before and
after the corrected validation campaigns.

The comparisons showed no replacement of the
original application pods, Traefik pods or
persistent volume claims during those campaigns.

The three historical application files also
retained their recorded SHA-256 hashes during
the final application validation.

These comparisons verify selected resource
identities and file contents. They do not
constitute a complete cluster state comparison.

## Cumulative experimental results

The following totals include successful campaigns
conducted across both clusters during the project.

| Metric | Result |
|---|---:|
| Runtime SecurityContext checks | 690/690 |
| RBAC authorization checks | 144/144 |
| Secure storage lifecycle scenarios | 28/28 |
| Storage persistence scenarios | 12/12 |
| Persistence HTTP validations | 28/28 |
| Nginx continuity HTTP requests | 120/120 |
| Gateway resilience HTTP requests | 300/300 |

The totals represent repeated test executions,
not an equivalent number of independent
security properties.

## Limitations

The validation cluster uses a single Kubernetes
node. The results do not establish resilience
against loss of an entire node.

Both clusters share the Docker network and cloud
provider process. Explicit context selection
reduces accidental cross-cluster operations
but does not provide complete network isolation.

The LoadBalancer addresses and administrative
ports are dynamically assigned.

Container security, storage and HTTP tests cover
specific failure scenarios rather than every
possible operational failure.

The temporary cluster was removed after completing
the validation campaigns. The final cleanup results
are recorded below.

## Final cleanup and regression validation

The temporary Traefik Service was deleted while
Cloud Provider KIND remained active.

The controller removed the validation LoadBalancer
without removing the original production LoadBalancer.

The validation KIND cluster was then deleted.

The original Kubernetes context remained active.

### Resource preservation

Resource identities were captured before and after
the cleanup operation.

| Resource | Preserved identities |
|---|---:|
| Application pods | 7/7 |
| Application PVCs | 3/3 |
| Traefik pods | 2/2 |
| Traefik Service | 1/1 |
| PersistentVolumes | 3/3 |
| Total | 16/16 |

All three resource comparison commands returned
exit status 0.

The three historical application files retained
their original SHA-256 hashes.

### Final availability checks

| Component | Result |
|---|---|
| Kubernetes nodes | 3/3 Ready |
| Application pods | 7/7 Running |
| Traefik pods | 2/2 Running |
| Application PVCs | 3/3 Bound |
| Gateway Programmed | True |
| Internal HTTP routing | 200 OK |
| Envoy HTTP routing | 200 OK |

Both HTTP requests returned the expected Nginx
page containing 615 bytes.

The remaining LoadBalancer retained its address
of 172.19.0.6. Its administrative port remained
published on host loopback interfaces only.

### Resource consumption

Docker container memory usage was recorded before
and after the temporary cluster was removed.

| Measurement | Memory usage |
|---|---:|
| Before cleanup | Approximately 4.06 GiB |
| After cleanup | Approximately 2.81 GiB |
| Observed reduction | Approximately 1.25 GiB |
| Relative reduction | Approximately 30.8% |

These values represent point-in-time container
memory measurements rather than total host
memory availability.

The fresh cluster validation and cleanup
were completed successfully on December 14, 2026.
