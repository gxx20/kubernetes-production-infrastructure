# Persistent Storage Infrastructure

## Overview

The storage infrastructure demonstrates how Kubernetes
preserves application data independently of the pod
lifecycle.

The implementation uses dynamic volume provisioning
through the Local Path Provisioner available in KIND.

Two workloads were deployed to evaluate persistent
storage with different Kubernetes controllers:

- A Deployment using an existing PersistentVolumeClaim.
- A StatefulSet using individual PersistentVolumeClaims
  generated through volumeClaimTemplates.

## Storage configuration

| Parameter | Configuration |
|---|---|
| StorageClass | standard |
| Provisioner | rancher.io/local-path |
| Reclaim policy | Delete |
| Volume binding mode | WaitForFirstConsumer |
| Volume expansion | Disabled |
| Access mode | ReadWriteOnce |
| Volume mode | Filesystem |
| Requested capacity per volume | 1 GiB |
| Total requested capacity | 3 GiB |
| Storage backend | HostPath |

The WaitForFirstConsumer binding mode delays volume
provisioning until a pod requires the storage.

This allows Kubernetes to consider node placement
before allocating a local volume.

## Architecture

    Kubernetes cluster
    |
    +-- Worker 1
    |   |
    |   +-- stateful-app-1
    |       |
    |       +-- data-stateful-app-1
    |           |
    |           +-- PersistentVolume
    |               +-- Local storage
    |
    +-- Worker 2
        |
        +-- storage-app
        |   |
        |   +-- application-data
        |       |
        |       +-- PersistentVolume
        |           +-- Local storage
        |
        +-- stateful-app-0
            |
            +-- data-stateful-app-0
                |
                +-- PersistentVolume
                    +-- Local storage

This diagram represents the observed workload placement
during the experiments.

Each persistent volume is associated with a specific
worker through node affinity.

## Deployment-based persistent storage

The storage-app Deployment runs a single BusyBox
container with a persistent volume mounted at /data.

The application-data PVC requests 1 GiB of storage
from the standard StorageClass.

The Deployment uses the Recreate update strategy
to avoid overlapping replicas during planned updates.

### Deployment instructions

Apply the PVC:

    kubectl --context kind-production-lab apply \
      -f manifests/storage/base/pvc.yaml

Deploy the application:

    kubectl --context kind-production-lab apply \
      -f manifests/storage/base/deployment.yaml

Wait for the application:

    kubectl --context kind-production-lab \
      -n production rollout status \
      deployment/storage-app --timeout=120s

### Dynamic provisioning

Initially, the PVC remained in the Pending state
because no pod was consuming the requested storage.

After the Deployment was created, the provisioner
allocated a PersistentVolume and associated it with
the PVC.

Both resources transitioned to the Bound state.

The generated volume used a HostPath directory on
production-lab-worker2.

### Manual persistence experiment

A test file was written to the mounted volume.

The original pod was deleted and Kubernetes created
a replacement pod using the same PVC.

| Parameter | Before | After |
|---|---|---|
| Pod suffix | wg9sw | m82ld |
| Pod IP | 10.244.1.7 | 10.244.1.8 |
| Worker | Worker 2 | Worker 2 |
| PVC | application-data | Unchanged |
| PV | pvc-2c93d42f... | Unchanged |
| File content | Present | Preserved |
| SHA-256 | Initial value | Identical |

The SHA-256 comparison confirmed that the file
content remained unchanged after pod replacement.

## StatefulSet-based persistent storage

The StatefulSet runs two BusyBox HTTP servers.

Each replica has a stable ordinal identity and
an individual persistent volume.

The HTTP servers expose the contents of their
respective /data directories on port 8080.

### Deployment configuration

| Parameter | Value |
|---|---|
| StatefulSet | stateful-app |
| Namespace | production |
| Replicas | 2 |
| Pod management policy | OrderedReady |
| Update strategy | RollingUpdate |
| PVC retention when deleted | Retain |
| PVC retention when scaled | Retain |
| Storage per replica | 1 GiB |

### Deployment instructions

Create the Headless Service:

    kubectl --context kind-production-lab apply \
      -f manifests/storage/base/headless-service.yaml

Deploy the StatefulSet:

    kubectl --context kind-production-lab apply \
      -f manifests/storage/base/statefulset.yaml

Wait for both replicas:

    kubectl --context kind-production-lab \
      -n production rollout status \
      statefulset/stateful-app --timeout=180s

## Stable network identities

The Headless Service provides direct DNS resolution
of individual pod addresses without a virtual
ClusterIP.

The following DNS identities were validated:

    stateful-app.production.svc.cluster.local

    stateful-app-0.stateful-app.production.svc.cluster.local

    stateful-app-1.stateful-app.production.svc.cluster.local

The service-level DNS query returned both pod
addresses.

Individual DNS queries resolved to their respective
pods.

HTTP requests were sent directly to the container
port 8080 because the Headless Service does not
perform conventional Service port translation.

## Independent persistent volumes

The StatefulSet automatically generated two PVCs.

| Pod | PersistentVolumeClaim |
|---|---|
| stateful-app-0 | data-stateful-app-0 |
| stateful-app-1 | data-stateful-app-1 |

Different content was written to the index.html file
in each volume.

HTTP requests to the individual pod DNS names
returned the corresponding content.

The different SHA-256 hashes confirmed that the
replicas stored independent data.

## StatefulSet replacement experiment

The first StatefulSet pod was deleted while the
second remained operational.

| Parameter | Before | After |
|---|---|---|
| Pod name | stateful-app-0 | Unchanged |
| Pod IP | 10.244.1.10 | 10.244.1.11 |
| Pod UID | 0986c971... | f6864448... |
| DNS identity | Initial name | Unchanged |
| PVC | data-stateful-app-0 | Unchanged |
| PV | pvc-cfe55efb... | Unchanged |
| SHA-256 | Initial value | Identical |
| HTTP access | Successful | Successful |

The recovery check completed in 37 seconds.

The replacement pod retained its logical identity
and recovered its original persistent data.

The second pod retained its original UID and data.

## StatefulSet scaling experiment

The StatefulSet was scaled from two replicas to one
and subsequently restored to two replicas.

During the scale-down operation, stateful-app-1
was removed while its PVC and PV remained bound.

The remaining replica was accessible during the
HTTP verification.

After scaling up, the second pod recovered its
original data.

| Parameter | Before | After |
|---|---|---|
| Replicas | 2 | 2 |
| Pod name | stateful-app-1 | Unchanged |
| Pod IP | 10.244.2.15 | 10.244.2.16 |
| Pod UID | b7c05110... | 5f96da9d... |
| PVC UID | aae941a1... | Unchanged |
| PV | pvc-aae941a1... | Unchanged |
| SHA-256 | Initial value | Identical |

The scale-up operation completed in 7 seconds.

The results confirmed that the configured retention
policy preserved the PVC during replica reduction.

## Automated persistence validation

The storage experiments were automated in:

    scripts/test-storage-persistence.sh

The script performs the following operations:

1. Checks workload availability.
2. Generates uniquely named test files.
3. Records pod and storage identities.
4. Calculates SHA-256 hashes.
5. Deletes and replaces application pods.
6. Verifies persistent data integrity.
7. Validates HTTP access through stable DNS names.
8. Performs StatefulSet scale-down and scale-up.
9. Removes the generated test files.
10. Reports test results and recovery durations.

The script attempts to restore two StatefulSet
replicas if an error occurs during scaling.

### Running the automated test

    KUBE_CONTEXT=kind-production-lab ./scripts/test-storage-persistence.sh

The test intentionally replaces pods and temporarily
reduces the StatefulSet replica count.

It is intended for a controlled laboratory environment.

## Experimental results

The manual and automated experiments were performed
on December 13, 2026.

| Metric | Manual | Automated |
|---|---|---|
| Deployment persistence | Passed | Passed |
| Deployment recovery | Not measured | 32 s |
| StatefulSet persistence | Passed | Passed |
| StatefulSet recovery | 37 s | 37 s |
| StatefulSet scale-up | 7 s | 6 s |
| Data integrity | Passed | Passed |
| Storage identity preservation | Passed | Passed |

All three automated persistence tests passed.

All seven HTTP content validations succeeded.

At the end of the automated experiment, the
Deployment had one available replica and the
StatefulSet had two ready replicas.

All three PVCs remained bound to their original
persistent volumes.

## Operational considerations

The StatefulSet PVC retention policy and the
PersistentVolume reclaim policy serve different
purposes.

The Retain setting preserves StatefulSet PVCs
during scaling and StatefulSet deletion.

The Delete reclaim policy can remove the underlying
volume and its data when its PVC is deleted.

PVC deletion must therefore be handled carefully.

## Experimental limitations

The Local Path Provisioner provides node-local
storage rather than distributed storage.

The experiments demonstrate persistence across
pod replacement and StatefulSet scaling.

They do not demonstrate:

- Data replication between Kubernetes workers.
- Recovery after permanent worker loss.
- Physical host fault tolerance.
- Backup and disaster recovery.
- Storage performance under concurrent workloads.
- Enforced storage capacity quotas.

The HTTP checks validate connectivity and returned
content at specific points in the experiments.

They do not establish uninterrupted HTTP availability.

Recovery measurements include termination and
workload readiness checks. They do not represent
precise application downtime.

A production environment would require a storage
solution selected according to its availability,
durability, performance and recovery requirements.

## References

- https://kubernetes.io/docs/concepts/storage/
- https://kubernetes.io/docs/concepts/storage/persistent-volumes/
- https://kubernetes.io/docs/concepts/storage/storage-classes/
- https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/
- https://kubernetes.io/docs/concepts/services-networking/service/
- https://github.com/rancher/local-path-provisioner

## Post-Restart Persistence Validation

An additional persistence experiment was performed on
December 13, 2026, following a Docker Desktop restart
during the load balancer security improvements.

All three Kubernetes nodes returned to the Ready state,
and all persistent volume claims remained Bound to their
original persistent volumes.

The reference files were verified using SHA-256 checksums.

| Workload | File | Result |
| --- | --- | --- |
| storage-app | /data/test.txt | Unchanged |
| stateful-app-0 | /data/index.html | Unchanged |
| stateful-app-1 | /data/index.html | Unchanged |

Reference SHA-256 checksums:

    storage-app:
    c2b71e0ccde05ae32e0c65236a129c64c21db91df79091d9ae060e7973ca8414

    stateful-app-0:
    48f578c1cb04e43f97fe9c8e00f2ea111a2a71eaf66712da97376cfd67b07206

    stateful-app-1:
    3287ac401b3d27d16a62080e1540e53741cb9c8cf5a2105465600502af9a2b33

All three checksums matched their original values.

This experiment demonstrates data persistence across a
Docker Desktop restart while the original KIND node
containers and their storage remain intact.

It does not demonstrate recovery following node destruction,
physical disk failure, or permanent storage loss.
