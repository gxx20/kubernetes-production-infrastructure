# Secure Dynamic Storage Provisioning

## Objective

The original KIND storage configuration dynamically
created local volume directories owned by root,
with permissions of 0777.

These permissions allowed non-root applications to
write data, but also permitted access by other
users according to the Unix permission model.

The storage configuration was updated to create
application volumes with explicit ownership and
more restrictive permissions.

## Architecture

The storage infrastructure uses Rancher Local Path
Provisioner v0.0.37.

The provisioner creates directories on Kubernetes
nodes and exposes them through PersistentVolumes.

The storage binding mode is WaitForFirstConsumer.
Volume provisioning therefore takes pod scheduling
requirements into account.

The Delete reclaim policy removes dynamically
provisioned volumes when their claims are deleted.

## Provisioner configuration

The provisioner upgrade and configuration are
stored in:

- manifests/storage/provisioner-upgrade-patch.yaml
- manifests/storage/provisioner-config-patch.yaml
- manifests/storage/secure-storageclass.yaml

The updated setup script creates volume directories
and applies the requested ownership and permissions.

The configuration uses the VOL_USER, VOL_GROUP
and VOL_PERM environment variables supplied by
the provisioner.

The helper container uses BusyBox 1.37, which
provides the required filesystem commands.

The original helper image was replaced after
provisioning attempts failed because the required
chown command was unavailable.

## StorageClasses

| Property | standard | secure-local |
|---|---|---|
| Provisioner | rancher.io/local-path | rancher.io/local-path |
| Owner UID | 0 | 10001 |
| Owner GID | 0 | 10001 |
| Directory mode | 0777 | 0750 |
| Reclaim policy | Delete | Delete |
| Binding mode | WaitForFirstConsumer | WaitForFirstConsumer |
| Default class | Yes | No |

The standard StorageClass remains available for
compatibility with the original KIND configuration.

New application volumes should use secure-local.

## Installation

The storage installation script requires an explicit
Kubernetes context.

    KUBE_CONTEXT=kind-production-lab ./scripts/install-secure-storage.sh

The script validates the configuration patches,
updates the provisioner, waits for its deployment
and creates the secure StorageClass.

It also verifies the installed provisioner version.

Repeated installations returned unchanged resource
configurations, providing evidence of idempotence
for the tested cluster state.

## Kustomize deployment

The storage manifests are organized into a reusable
base and two deployment overlays.

    manifests/storage/
        base/
        overlays/
            existing/
            secure/

The existing overlay preserves the StorageClass
references of the original application volumes.

    kubectl --context kind-production-lab apply -k manifests/storage/overlays/existing

The secure overlay selects secure-local for new
application volumes.

    kubectl --context kind-validation-lab apply -k manifests/storage/overlays/secure

The secure overlay must not be applied directly
to the existing stateful installation as a
StorageClass migration procedure.

Existing PVCs and StatefulSet volume claim
templates have restrictions on field updates.

## Existing volume migration

The original application volumes were retained.

Their directory ownership was changed to
10001:10001 and their permissions to 0750.

The reference files were assigned ownership
10001:10001 and permissions of 0640.

SHA-256 comparisons confirmed that the reference
file contents remained unchanged during the
migration.

The original production PVCs still use the
standard StorageClass.

Scaling that installation beyond its existing
volume claims can create new standard volumes.
Those volumes would require a separate migration
or a redesigned deployment procedure.

## Automated lifecycle validation

Run the lifecycle tests with:

    KUBE_CONTEXT=kind-validation-lab ./scripts/test-secure-storage.sh

The script creates a temporary namespace and
isolates its test resources from the application
namespace.

| Test | Validation |
|---|---|
| T1 | Provisioner and StorageClass availability |
| T2 | Secure dynamic volume provisioning |
| T3 | Ownership and directory permissions |
| T4 | Non-root file creation |
| T5 | Persistence after pod replacement |
| T6 | Standard StorageClass compatibility |
| T7 | Automatic deletion and cleanup |

The test records the PVC identity, PV identity,
file hash and filesystem permissions.

After pod replacement, the script verifies that
the pod identity changed while the persistent
storage and file contents remained unchanged.

The cleanup phase checks that both temporary
volume directories are removed from the
corresponding KIND nodes.

## Experimental results

Four automated campaigns were completed on
December 13-14, 2026, across the production
and validation clusters.

| Metric | Result |
|---|---:|
| Completed campaigns | 4/4 |
| Lifecycle scenarios passed | 28/28 |
| Application PVCs preserved per campaign | 3/3 |
| Secure volume owner | 10001:10001 |
| Secure directory mode | 0750 |
| Secure test file mode | 0640 |

The final campaign completed on December 14, 2026
using namespace storage-test-20261214110714-37719.

The secure test file SHA-256 remained unchanged
after pod replacement:

    90463e5579c75f74e8ea205bee5e529496986dd67bd0d58e1219f3b82457b8e5

Both temporary volume directories were removed.
The temporary namespace was deleted, leaving
the three application volumes intact.

## Limitations

Local Path Provisioner provides node-local storage.
It is not a distributed storage system.

Persistent data can survive pod replacement,
but loss of the underlying KIND node can result
in data loss.

The requested PVC capacity is not a guarantee
of an enforced filesystem quota.

Unix permissions restrict ordinary process access,
but do not provide encryption at rest.

Deleting a PVC with the Delete reclaim policy can
remove the associated persistent data.

Namespace cleanup is attempted after test failures,
but complete physical cleanup following every
possible failure has not been independently tested.

A production deployment would require an appropriate
storage backend, backup procedures and recovery tests.
EOF