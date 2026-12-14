# Network Security and Network Policies

## 1. Overview

This project implements network segmentation in a multi-node
Kubernetes environment using Kubernetes NetworkPolicies.

The objective is to reduce unnecessary communication between
workloads while preserving application availability, DNS resolution,
persistent storage operations, and external gateway connectivity.

The network security model follows the principle of least privilege:
traffic is denied by default and explicitly authorized when required.

## 2. Environment

The implementation was validated in the following environment:

- Kubernetes v1.37.0
- KIND v0.33.0
- Kindnet CNI with NetworkPolicy enforcement
- One control-plane node
- Two worker nodes
- Traefik Gateway API implementation
- CoreDNS for internal service discovery
- IPv4 pod and service networks

The production namespace contains seven application and diagnostic
pods, three persistent volume claims, and four NetworkPolicies.

## 3. Network Security Principles

Kubernetes NetworkPolicies control network communication at the
IP address and transport port levels.

Ingress policies regulate incoming traffic to selected pods.
Egress policies regulate outgoing traffic from selected pods.

A pod becomes isolated in a given direction when a NetworkPolicy
selects it for that direction.

NetworkPolicies are additive. When multiple policies select a pod,
their allowed connections are combined.

For communication between two isolated pods to succeed, both the
source egress policy and the destination ingress policy must permit
the connection.

NetworkPolicies require a compatible network implementation.
Creating a policy through the Kubernetes API does not, by itself,
guarantee that traffic is filtered.

The Kindnet implementation was therefore validated through actual
network communication tests.

## 4. Production Network Architecture

The production network architecture separates application traffic,
diagnostic traffic, DNS resolution, and persistent storage workloads.

```mermaid
flowchart TD
    Client[External Docker network client]
    LB[Cloud Provider KIND LoadBalancer]
    Gateway[Traefik Gateway]
    Nginx[Nginx replicas]
    Diagnostic[Diagnostic network client]
    Stateful[StatefulSet replicas]
    DNS[CoreDNS]
    Storage[Storage workload]

    Client --> LB
    LB --> Gateway
    Gateway --> Nginx
    Diagnostic --> Gateway
    Diagnostic --> Nginx
    Diagnostic --> Stateful
    Diagnostic --> DNS
    Storage --- Volume[Persistent volume]
```

The storage workload does not require network access for its
persistent storage operations.

The diagnostic client provides an explicitly authorized source
for application connectivity and infrastructure validation.

## 5. Production NetworkPolicies

The production policies are stored in:

    security/network-policies/

### 5.1 Default Deny

File: `default-deny-all.yaml`

This policy selects every pod in the production namespace.

Both ingress and egress isolation are enabled without defining
any allowed connections.

The policy establishes a restrictive baseline. Additional policies
authorize the communication required by individual workloads.

New pods are automatically selected by this policy, even when
their application labels are not known in advance.

### 5.2 Nginx Ingress

File: `allow-nginx-ingress.yaml`

Nginx pods accept incoming TCP traffic on port 8080 from:

- Traefik pods in the traefik namespace.
- The authorized diagnostic client in the production namespace.

Traefik sources are selected using both namespace and pod labels.

This avoids authorizing every pod in the traefik namespace.

The policy preserves external gateway access while preventing
unnecessary direct access from unrelated application workloads.

### 5.3 Stateful Application Ingress

File: `allow-stateful-ingress.yaml`

Stateful application pods accept incoming TCP traffic on port 8080
from the authorized diagnostic client.

The policy preserves application-level storage validation while
preventing unrelated workloads from accessing the HTTP servers.

Persistent volume operations do not require additional network
permissions in this local storage architecture.

### 5.4 Diagnostic Egress

File: `allow-diagnostic-egress.yaml`

The diagnostic client is authorized to communicate with:

- Nginx pods on TCP port 8080.
- Stateful application pods on TCP port 8080.
- Traefik pods on TCP port 8000.
- CoreDNS pods on UDP and TCP port 53.

The diagnostic client is selected using both application and
component labels.

DNS access does not authorize access to CoreDNS metrics on TCP
port 9153.

All other outgoing communications remain restricted unless
explicitly authorized by another applicable policy.

## 6. Authorized Communication Matrix

| Source | Destination | Protocol | Destination port | Expected result |
|---|---|---|---:|---|
| Traefik | Nginx | TCP | 8080 | Allowed |
| Diagnostic client | Nginx | TCP | 8080 | Allowed |
| Diagnostic client | Stateful application | TCP | 8080 | Allowed |
| Diagnostic client | Traefik | TCP | 8000 | Allowed |
| Diagnostic client | CoreDNS | UDP | 53 | Allowed |
| Diagnostic client | CoreDNS | TCP | 53 | Allowed |
| Diagnostic client | CoreDNS metrics | TCP | 9153 | Denied |
| Unrelated test client | Nginx | TCP | 8080 | Denied |
| Unrelated test client | Stateful application | TCP | 8080 | Denied |
| Storage workload | Unrelated test server | TCP | 8080 | Denied |
| Newly created unmatched pod | Unrelated test server | TCP | 8080 | Denied |

The matrix describes selected communication paths validated in
the project. It is not an exhaustive security assessment of every
possible cluster connection.

## 7. Experimental Validation

Before applying restrictive policies to production, isolated
experimental environments were created.

The experimental manifests are stored in:

    security/network-policy-tests/

The workloads include:

- A single-port HTTP server.
- A dual-port HTTP server.
- Two local clients with different access labels.
- Two clients in a separate namespace.
- A decoy server sharing the primary server's application label.
- A ClusterIP Service exposing two HTTP ports.
- A probe workload for testing automatic isolation.

The test workloads use restricted security contexts, non-root
identities, dropped Linux capabilities, read-only root filesystems,
and disabled ServiceAccount token automounting.

### 7.1 Ingress and Egress

Default Deny policies were tested independently for incoming
and outgoing communication.

Selective authorization was subsequently introduced to confirm
that only matching workloads could communicate.

Removing the experimental policies restored connectivity.

### 7.2 Dynamic Label Selection

The access labels of two running client pods were exchanged.

The previously authorized client became restricted, while the
previously restricted client obtained access.

The experiment demonstrated that policy selection follows
workload labels rather than fixed pod names or IP addresses.

The original labels were restored after validation.

### 7.3 Port and Service Filtering

The dual-port HTTP server listens on TCP ports 8080 and 9090.

A Kubernetes Service exposes the following port mappings:

| Service port | Target port |
|---:|---:|
| 80 | 8080 |
| 81 | 9090 |

The tests verified that authorized traffic could reach port 8080
while traffic to port 9090 remained restricted.

Communication was tested through:

- Direct pod IP addresses.
- Kubernetes Service IP addresses.
- Kubernetes Service DNS names.

The observed Service filtering behavior was validated with
the Kindnet implementation used in this project.

### 7.4 DNS and Metrics Isolation

The DNS tests verified that restricting egress could prevent
internal name resolution.

An explicit DNS policy restored access to CoreDNS on UDP and
TCP port 53.

Access to CoreDNS metrics remained restricted.

Positive controls from an unrestricted peer confirmed that
the metrics endpoints remained operational.

TCP port 53 connectivity was tested separately. This establishes
TCP reachability but does not validate a complete DNS transaction
over TCP.

### 7.5 Cross-Namespace Filtering

Cross-namespace policies were tested using namespaceSelector
and podSelector in the same peer definition.

A decoy server shared the same application label as the
authorized server but belonged to another namespace.

The authorized destination remained reachable while the decoy
was restricted.

The tests demonstrated the importance of combining namespace
and workload selection.

### 7.6 Combined Policies

Ingress and egress restrictions were applied simultaneously.

Communication succeeded only when both applicable directions
permitted the connection.

Combined filtering was also validated through Kubernetes Services.

### 7.7 Future Workload Isolation

A new HTTP server pod was created after Default Deny policies
had already been installed.

Localhost communication confirmed that the application was
running correctly.

External ingress and outgoing communication were restricted.

After removing the temporary policies, connectivity was restored
to the same workload.

## 8. Production Deployment Strategy

The production policies were introduced incrementally.

The deployment sequence was:

1. Validate existing application communication.
2. Apply the Nginx ingress policy.
3. Validate direct and gateway-based HTTP access.
4. Apply the StatefulSet ingress policy.
5. Validate persistent application access.
6. Apply the diagnostic egress policy.
7. Validate DNS and authorized application connectivity.
8. Apply Default Deny.
9. Verify allowed and restricted network paths.
10. Validate application recovery and storage persistence.

Each stage included connectivity and infrastructure checks.

This approach reduced the risk of introducing multiple
unidentified restrictions at the same time.

## 9. Availability and Persistence Validation

Network segmentation must not prevent required application
operations.

The following recovery tests were performed with all four
production NetworkPolicies active.

| Scenario | Observed recovery duration | Result |
|---|---:|---|
| Nginx pod replacement | 7 seconds | 40/40 HTTP checks |
| Traefik pod replacement | 11 seconds | 60/60 HTTP checks |
| Storage Deployment recovery | 31 seconds | Data preserved |
| StatefulSet pod replacement | 36 seconds | Data preserved |
| StatefulSet scale-up | 6 seconds | Data preserved |

The storage validation completed all three persistence
scenarios and seven HTTP checks.

The original storage files retained their SHA-256 checksums.

These measurements describe individual laboratory experiments.
They do not establish production service-level guarantees.

## 10. Persistence Test Compatibility Incident

The original storage persistence script used the storage
workload as the source of HTTP requests to StatefulSet pods.

After Default Deny was introduced, the HTTP validation failed.

The storage workload did not have an authorized outgoing
network path, and the StatefulSet ingress policy did not
authorize it as a source.

The HTTP server and persistent data remained available.

The persistence script was corrected to use the authorized
diagnostic client. A readiness check was also introduced before
starting disruptive recovery scenarios.

The correction preserved the restrictive network security model.

No additional network permissions were granted to the storage
workload.

The corrected script subsequently completed all persistence
and HTTP validation scenarios.

Related commit:

    09ade76 fix(storage): use authorized diagnostic client for persistence tests

## 11. Automated NetworkPolicy Validation

The automated validation script is located at:

    scripts/test-network-policies.sh

It uses Bash and the Python standard library.

The script requires an explicitly selected Kubernetes context
and discovers two ready worker nodes dynamically.

Each execution creates two uniquely named temporary namespaces
with Restricted Pod Security Admission labels.

Existing experimental manifests are adapted in memory to match
the temporary namespaces and discovered worker nodes.

The original manifests are not modified.

### 11.1 Execution

From the repository root:

    KUBE_CONTEXT=kind-production-lab \
      ./scripts/test-network-policies.sh

The normal execution performs 17 network validation campaigns.

### 11.2 Automated Test Coverage

| Campaign | Checks |
|---|---:|
| Temporary workload readiness | 1 |
| T1 - Baseline connectivity | 32 |
| T2 - Default Deny Ingress | 4 |
| T3 - Selective Ingress | 4 |
| T4 - Ingress restoration | 4 |
| T5 - Default Deny Egress | 2 |
| T6 - Selective Egress | 2 |
| T7 - Dynamic label selection | 2 |
| T8 - Egress restoration | 2 |
| T9 - Ingress port filtering | 12 |
| T10 - Egress port filtering | 12 |
| T11 - DNS filtering | 26 |
| T12 - Cross-namespace Ingress | 4 |
| T13 - Cross-namespace Egress | 6 |
| T14 - Combined policies | 4 |
| T15 - Cross-namespace restoration | 6 |
| T16 - Combined Service filtering | 12 |
| T17 - Future workload isolation | 8 |
| Temporary namespace cleanup | 1 |
| Production resource comparison | 1 |
| Total | 145 |

### 11.3 HTTP Result Classification

An authorized HTTP test requires:

- A successful command exit status.
- An HTTP 200 response.
- The expected application response body.

A restricted HTTP test requires two consecutive matching
network timeout results.

DNS errors, missing pods, connection refusals, incorrect response
bodies, and other unexpected errors are not accepted as successful
network isolation.

Retries are bounded to accommodate policy propagation delays.

The tests use positive controls and connectivity restoration
checks to distinguish expected filtering from application failure.

### 11.4 Failure Handling

The script supports three execution modes.

| Mode | Purpose |
|---|---|
| normal | Execute all validation campaigns |
| failure | Inject an incorrect expected HTTP response |
| interrupt | Generate a controlled SIGTERM interruption |

Controlled failure:

    KUBE_CONTEXT=kind-production-lab \
    NETPOL_TEST_MODE=failure \
      ./scripts/test-network-policies.sh

Controlled interruption:

    KUBE_CONTEXT=kind-production-lab \
    NETPOL_TEST_MODE=interrupt \
      ./scripts/test-network-policies.sh

Both controlled fault modes are expected to return exit status 1.

An absent context, an invalid context, and an unsupported test
mode were also tested.

The five negative execution scenarios produced the expected
non-zero exit status.

### 11.5 Cleanup and Production Resource Comparison

Temporary namespaces are identified using unique names and
ownership labels.

The script checks namespace ownership before deletion and
verifies that deleted namespaces no longer exist.

Cleanup was validated after:

- Normal execution.
- A controlled HTTP validation failure.
- A controlled SIGTERM interruption.

Production pod, persistent volume claim, and NetworkPolicy
identities and specifications are compared before and after
the experimental campaigns.

The comparison does not represent a complete snapshot of the
cluster or the contents of persistent volumes.

### 11.6 Residual Resource Inspection

If an execution is interrupted unexpectedly, inspect the
temporary namespaces using:

    kubectl --context kind-production-lab get namespaces \
      -l app.kubernetes.io/managed-by=network-policy-tests

Review the namespace name and ownership labels before
performing any manual cleanup.

## 12. Validation Results

The script was developed through progressively expanded
validation campaigns.

| Normal execution | Passed checks | Failed checks |
|---|---:|---:|
| Baseline implementation | 35 | 0 |
| Ingress and egress implementation | 55 | 0 |
| Port, Service and DNS implementation | 105 | 0 |
| Complete implementation | 145 | 0 |
| Final regression validation | 145 | 0 |
| Total executed checks | 485 | 0 |

The final execution completed all 17 campaigns successfully.

The repeated executions include overlapping test scenarios
and must not be interpreted as 485 distinct security scenarios.

The final regression validation also included:

- Two SecurityContext validation executions.
- One RBAC validation execution with 48 checks.
- One Pod Security Admission execution with 15 checks.

All seven application and diagnostic pods remained ready.

Both Traefik replicas remained ready.

All three persistent volume claims remained bound.

The four production NetworkPolicies remained active.

No temporary namespaces from the automated validation remained.

Related commit:

    55b35e0 test(network): automate network policy validation and failure recovery

## 13. Limitations

This implementation is a production-oriented laboratory
environment rather than a certified production deployment.

The automated tests currently assume:

- An IPv4 Kubernetes network.
- At least two suitable worker nodes.
- Two ready CoreDNS endpoints.
- The cluster.local DNS domain.
- Restricted Pod Security Admission version v1.37.
- A compatible NetworkPolicy implementation.
- Sufficient administrative permissions to create namespaces,
  deploy test workloads, and inspect production resources.

NetworkPolicies operate primarily at the network and transport
layers. They do not provide HTTP application-level authorization,
workload identity verification, or traffic encryption.

Network policies are additive. An additional permissive policy
could expand the set of authorized connections.

Two consecutive timeouts provide stronger evidence than a single
failed request, but cannot independently prove the cause of every
network failure.

The test script uses baseline connectivity, positive controls,
and restoration checks to reduce this ambiguity.

Cleanup cannot be guaranteed after SIGKILL, host failure,
interruption during resource creation, repeated termination
signals, or loss of Kubernetes API connectivity.

The automated script has been validated in the local KIND
environment. Execution on a GitHub Actions runner remains
to be validated.

## 14. Future Improvements

Potential improvements include:

- Integrating automated validation into GitHub Actions.
- Adding Kubernetes Secret management and TLS.
- Improving application and network observability.
- Adding continuous policy compliance validation.
- Evaluating compatibility with additional CNI implementations.
- Reducing assumptions about cluster DNS configuration.
- Expanding automated negative-result diagnostics.
- Adding application-level workload authentication.

## 15. Conclusion

The implementation establishes a restrictive network baseline
while preserving required application communication.

The experiments demonstrate default isolation, selective
authorization, dynamic label selection, port restrictions,
DNS filtering, cross-namespace filtering, and combined policies.

Application recovery and storage persistence remained functional
under the production security configuration.

Automated validation provides a repeatable foundation for
future infrastructure changes and continuous integration.


## 16. Experimental Environment Cleanup

After the automated validation script and network security
documentation were completed, the original experimental
namespaces were removed.

The cleanup removed the following resources:

- network-policy-validation namespace.
- network-policy-peer namespace.
- Seven experimental pods.
- One experimental ClusterIP Service.

The original experimental manifests remain version-controlled
to preserve test reproducibility.

Before and after the cleanup, the identities and specifications
of fourteen production resources were compared:

- Seven application and diagnostic pods.
- Three persistent volume claims.
- Four NetworkPolicies.

The comparison confirmed that these resources remained unchanged.

Post-cleanup validation produced the following results:

| Validation | Result |
|---|---|
| Production resource comparison | Passed |
| Nginx HTTP connectivity | HTTP 200 |
| StatefulSet replica 0 | HTTP 200 |
| StatefulSet replica 1 | HTTP 200 |
| Traefik gateway connectivity | HTTP 200 |
| Internal DNS resolution | Passed |
| Original persistent file checksums | 3/3 preserved |
| Kubernetes nodes | 3/3 Ready |
| Production pods | 7/7 Ready |
| Traefik replicas | 2/2 Ready |
| Persistent volume claims | 3/3 Bound |
| Production NetworkPolicies | 4/4 active |

The Envoy administration port remained published exclusively
on the host loopback interfaces.

No experimental namespaces remained after the cleanup.

These checks confirmed that the experimental environments could
be removed without modifying the inspected production resources
or disrupting the tested application communication paths.

