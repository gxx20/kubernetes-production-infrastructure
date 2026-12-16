# Kubernetes Disaster Recovery

## 1. Objective

This experiment validates etcd backup and restoration
following a simulated loss of Kubernetes resources.

The existing encryption-lab cluster was used to isolate
the experiment from the main production laboratory.

## 2. Environment

| Component | Version |
|---|---|
| Kubernetes | v1.37.0 |
| etcd | 3.7.0 |
| etcdctl | 3.7.0 |
| etcdutl | 3.7.0 |
| Cluster | encryption-lab |
| Backup protection | GPG AES-256 |

## 3. Backup Procedure

A dedicated namespace named disaster-recovery was created.

Two resources were introduced:

- recovery-config ConfigMap.
- recovery-secret Secret.

An etcd snapshot was generated using authenticated TLS
communication with the local etcd endpoint.

| Snapshot measurement | Result |
|---|---|
| Size | 5.2 MB |
| Revision | 62063 |
| Total keys | 341 |
| Snapshot hash | 3d44f9be |
| Snapshot transfer duration | 54.28 ms |
| SHA-256 verification | Passed |

The snapshot was copied to the local .etcd-backups/
directory, which is excluded from Git.

The encryption provider configuration was separately
protected using GPG symmetric AES-256 encryption.
Its decrypted content was verified against the original.

## 4. Restoration Procedure

The snapshot was restored using etcdutl into a separate
data directory.

Revision bumping and compaction marking were enabled
to invalidate obsolete Kubernetes watch revisions.

| Revision | Value |
|---|---:|
| Original revision | 62063 |
| Restored revision | 1000062063 |

The original etcd data directory was preserved.

The two demonstration resources were deleted to
simulate accidental data loss.

Control-plane static Pod manifests were temporarily
removed from their active directory.

The etcd hostPath was changed to point to the restored
database at /var/lib/etcd/recovered.

After etcd became healthy, the Kubernetes API server,
controller manager and scheduler were restarted.

## 5. Recovery Results

The Kubernetes API successfully returned a ready status.

Both deleted resources were recovered from the snapshot.

The ConfigMap contained its original version and message.

The restored Secret was successfully decrypted by the
Kubernetes API server, and its content matched the
original demonstration value.

| Validation | Result |
|---|---|
| Snapshot integrity | Passed |
| Encryption configuration backup | Passed |
| Offline database restoration | Passed |
| Restored etcd endpoint health | Passed |
| Kubernetes API availability | Passed |
| ConfigMap recovery | Passed |
| Encrypted Secret recovery | Passed |
| Production cluster node availability | 3/3 Ready |
| Production GitOps regression tests | 61/61 |

## 6. Security Considerations

Snapshot files may contain sensitive cluster information.

Backups are excluded from Git and protected by
restrictive local filesystem permissions.

The encryption configuration is backed up separately
in encrypted form.

Neither snapshots nor encryption keys are published
to GitHub.

## 7. Limitations

This experiment demonstrates local logical recovery
on a single-control-plane Kubernetes laboratory.

It does not provide:

- Automated scheduled backups.
- Off-site backup storage.
- Multi-member etcd disaster recovery.
- Persistent application volume recovery.
- Protection against physical loss of the host.
- A formally measured recovery time objective.

The etcd snapshot remains a sensitive local file.

The recovery used the existing active encryption
configuration. Its encrypted backup was verified
separately rather than used during cluster restoration.

## 8. Conclusion

The experiment demonstrated successful recovery of
Kubernetes resources after simulated accidental deletion.

Both ordinary configuration data and encrypted Secrets
were recovered without modifying the main production
laboratory.

This completes the disaster recovery objectives of
the Master's-level infrastructure project.
