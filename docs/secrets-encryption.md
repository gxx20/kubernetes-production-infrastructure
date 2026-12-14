# Kubernetes Secrets Encryption at Rest

## 1. Overview

This project implements encryption at rest for Kubernetes
Secrets in a dedicated experimental cluster.

The objective is to protect sensitive application data stored
in etcd while maintaining Secret accessibility through the
Kubernetes API.

The implementation covers encryption configuration, migration
of existing Secrets, key rotation, encrypted key backups,
recovery validation and automated storage inspection.

A separate cluster was used to prevent experimental changes
from affecting the main infrastructure.

## 2. Environment

The implementation was validated using:

- Kubernetes v1.37.0
- KIND v0.33.0
- Docker Desktop on macOS ARM64
- One dedicated experimental control-plane node
- Kubernetes API Server
- etcd
- Python 3
- GnuPG
- Secretbox encryption provider

The experimental cluster uses the following context:

    kind-encryption-lab

The main infrastructure uses a separate context:

    kind-production-lab

The production cluster contains one control-plane node
and two worker nodes.

The experimental cluster configuration is stored in:

    cluster/encryption-lab.yaml

## 3. Kubernetes Secret Security

### 3.1 Base64 encoding

Kubernetes represents Secret data using Base64 encoding
in its API representation.

Base64 is an encoding mechanism, not encryption.

Without encryption at rest, sensitive Secret data may be
recoverable by an actor with direct access to etcd.

### 3.2 Encryption at rest

Encryption at rest protects Secret data before it is
written to persistent storage.

The Kubernetes API Server performs encryption before
writing Secret records to etcd.

When an authorized client retrieves a Secret, the API
Server decrypts the stored data transparently.

Encryption at rest complements authentication,
authorization, RBAC and transport encryption.

It does not replace these security mechanisms.

## 4. Encryption Architecture

```mermaid
flowchart TD
    Client[Kubernetes API client]
    Auth[Authentication and authorization]
    API[Kubernetes API Server]
    Provider[Secretbox encryption provider]
    Key[Active encryption key]
    ETCD[(etcd)]
    Backup[Encrypted GPG key backup]

    Client --> Auth
    Auth --> API
    API --> Provider
    Key --> Provider
    Provider -->|Encrypted records| ETCD
    ETCD -->|Encrypted records| Provider
    Provider -->|Decrypted data| API
    API --> Client
    Key -.-> Backup
```

The API Server configuration is stored inside the
experimental control-plane node:

    /etc/kubernetes/encryption/encryption-config.yaml

The encryption configuration is not included in Git
because it contains sensitive cryptographic material.

## 5. Secretbox Encryption Provider

The Secretbox provider uses authenticated encryption
based on XSalsa20 and Poly1305.

XSalsa20 provides confidentiality.

Poly1305 provides message authentication and integrity
protection.

Each configured Secretbox key contains 32 bytes of
cryptographic key material.

Encrypted Kubernetes storage records contain a prefix
identifying the provider, format version and key name.

The final validated storage prefix is:

    k8s:enc:secretbox:v1:key2:

The key name is an identifier and does not expose
the underlying cryptographic key material.

## 6. Initial Encryption Validation

The initial experiment compared unencrypted and encrypted
Secret records directly in etcd.

Synthetic public markers were used instead of real
application credentials.

The validation included:

- Kubernetes API accessibility
- API and etcd inventory consistency
- Storage encryption prefix inspection
- Plaintext marker detection
- Existing Secret migration
- API Server readiness

Existing Secrets were rewritten through the Kubernetes
API after encryption was enabled.

The identity provider was subsequently removed from
the encryption configuration.

This prevents the configured provider chain from
falling back to unencrypted Secret storage.

## 7. Encryption Key Rotation

### 7.1 Rotation objective

Encryption key rotation replaces the key used for new
storage operations while preserving access to existing
encrypted data.

Removing an old key before migrating existing records
can make those records unreadable.

The rotation was therefore performed incrementally.

### 7.2 Rotation procedure

```mermaid
flowchart TD
    A[Initial encryption with key1]
    B[Introduce key2 as secondary key]
    C[Create encrypted key backup]
    D[Validate backup recovery]
    E[Promote key2]
    F[Restart API Server]
    G[Validate dual-key configuration]
    H[Rewrite existing Secrets]
    I[Inspect etcd encryption prefixes]
    J[Remove key1 from active configuration]
    K[Restart API Server]
    L[Validate existing and new Secrets]

    A --> B --> C --> D --> E --> F
    F --> G --> H --> I --> J --> K --> L
```

The first key in the Secretbox configuration is used
for new encryption operations.

Additional configured keys allow the API Server to
decrypt records encrypted with previous keys.

### 7.3 Dual-key validation

After promoting key2, the experimental cluster
contained six Secret records.

The initial distribution was:

| Encryption key | Secret records |
| --- | ---: |
| key1 | 5 |
| key2 | 1 |

The validation confirmed that new Secrets used key2
while existing Secrets encrypted with key1 remained
accessible.

Nineteen validation checks succeeded.

### 7.4 Existing Secret migration

Existing Secrets were rewritten through the Kubernetes
API using:

    kubectl --context kind-encryption-lab \
      get secrets --all-namespaces -o json |
    kubectl --context kind-encryption-lab \
      replace -f -

This operation causes existing Secret resources to be
processed using the current encryption configuration.

The migration result was independently inspected
directly in etcd.

| Encryption key | Before | After |
| --- | ---: | ---: |
| key1 | 5 | 0 |
| key2 | 1 | 6 |

All six active Secret records were confirmed to use
the Secretbox provider and key2.

### 7.5 Key retirement

After validating the migration, key1 was removed from
the active encryption configuration.

The key2 material was preserved without modification.

The previous dual-key configuration was retained
inside the experimental control-plane node for rollback.

Sixteen configuration and safety checks succeeded.

The active configuration now contains only key2.

## 8. Encrypted Key Backup

Both encryption keys were backed up independently
of the experimental control-plane container.

GnuPG symmetric encryption with AES-256 was used.

The encrypted backup is stored locally under:

    .local-secrets/encryption-lab/

The backup file uses permission mode 600.

The parent directory is excluded from Git.

The backup validation confirmed:

- Successful encrypted backup creation
- Successful backup decryption
- Matching original and recovered configuration hashes
- Recovery of both encryption keys
- Restricted file permissions
- Git exclusion

On macOS, pinentry-mac was configured to provide
passphrase entry through GPG Agent.

The passphrase and cryptographic key material are not
stored in the repository.

## 9. API Server Restart and Recovery

The experimental API Server was restarted after
retiring key1.

The container runtime replaced the API Server container
and Kubernetes readiness checks were monitored.

The observed recovery time was 15.6 seconds.

Temporary readiness failures occurred during startup
while initialization hooks were completing.

The API Server subsequently became ready.

All six existing Secrets remained readable.

Their data was compared before and after the restart.

Fourteen validation checks succeeded.

No Secret data loss was observed during this test.

## 10. Final Functional Validation

A temporary Secret was created after restarting
the API Server with only key2 configured.

The validation confirmed:

- Existing Secrets remained readable.
- Existing records were encrypted with key2.
- A new Secret could be created.
- The new Secret could be retrieved through the API.
- Its etcd record used the expected encryption prefix.
- Its public test marker was absent from stored data.
- The temporary Secret was removed successfully.
- The original Secret inventory was restored.
- Both cluster API Servers remained ready.

The final functional validation completed with:

| Metric | Result |
| --- | ---: |
| Existing Secrets | 6 |
| Secrets encrypted with key1 | 0 |
| Secrets encrypted with key2 | 6 |
| Successful checks | 21 |
| Failed checks | 0 |

## 11. Automated Storage Validation

The reusable validation script is located at:

    scripts/test-encryption-at-rest.py

The script dynamically retrieves Secret inventories
from Kubernetes and etcd.

It recognizes the following encryption providers:

- Secretbox
- AESCBC
- AESGCM

It verifies the expected provider, format version
and encryption key identifier.

Secret values and cryptographic key material are
not printed.

### 11.1 Positive validation

    python3 scripts/test-encryption-at-rest.py \
      --expected-provider secretbox \
      --expected-key key2

Observed result:

    Validated Secrets: 6
    Successful checks: 11
    Failed checks: 0
    Result: PASS

The process returned exit status 0.

### 11.2 Negative validation

    python3 scripts/test-encryption-at-rest.py \
      --expected-provider secretbox \
      --expected-key key1

The script detected all six records using an
unexpected encryption key.

The process returned exit status 1.

This intentional failure confirms that the validation
detects an incorrect encryption expectation.

The validation script performs read-only operations
and does not rotate encryption keys.

## 12. Troubleshooting

### 12.1 GPG passphrase entry

An initial backup attempt failed because GPG Agent
could not initialize its passphrase entry mechanism.

Installing pinentry-mac and updating the GPG Agent
configuration resolved the issue.

### 12.2 Incorrect encryption prefix

An intermediate validation script incorrectly expected
the AESCBC storage prefix.

The experimental cluster was actually configured
with Secretbox.

Direct storage inspection confirmed that the migration
had already succeeded.

The reusable validation script was updated to recognize
supported provider prefixes dynamically.

### 12.3 API Server initialization

Temporary readiness failures were observed while
the restarted API Server completed initialization.

The validation monitored readiness until the new
container became operational.

The final readiness and Secret integrity checks passed.

## 13. Security Considerations

The encryption configuration and key backups must
remain outside version control.

Access to the control-plane node and etcd should
be restricted to authorized administrators.

Key backups should be protected with strong
passphrases and restrictive filesystem permissions.

Retired keys may still be required to recover
historical etcd backups.

Encryption at rest does not prevent an authorized
Kubernetes API client from reading Secret data.

RBAC and workload security therefore remain essential.

## 14. Limitations

This implementation was validated in a local
KIND environment.

The experimental cluster uses one control-plane node
and does not provide API Server high availability.

The observed restart recovery time is specific
to the experimental environment.

The automated validation inspects current etcd records.

It does not validate historical etcd revisions.

Recovery of encryption keys was tested, but a complete
etcd snapshot restoration using these keys has not yet
been validated.

The encrypted backup is stored locally and does not
provide protection against complete host loss.

The full key rotation procedure was executed manually.
The reusable script currently automates validation,
not the rotation itself.

External key management systems and hardware-backed
key protection are outside the scope of this phase.

## 15. Conclusion

The experimental cluster successfully implements
Kubernetes Secret encryption at rest using Secretbox.

The encryption key was rotated from key1 to key2
without observed Secret data loss.

Existing Secret records were migrated, the old key
was retired from the active configuration, and new
Secret creation was validated.

Encrypted key backup and recovery were also tested.

The reusable validation script provides a foundation
for repeatable infrastructure security verification.

## 16. References

- Kubernetes: Encrypting Confidential Data at Rest
  https://kubernetes.io/docs/tasks/administer-cluster/encrypt-data/

- Kubernetes: Secrets
  https://kubernetes.io/docs/concepts/configuration/secret/

- Kubernetes: Good Practices for Kubernetes Secrets
  https://kubernetes.io/docs/concepts/security/secrets-good-practices/

- GnuPG Documentation
  https://www.gnupg.org/documentation/
