# Workload Security Context

## Objective

The application workloads initially relied on the default
container security settings. Six of the seven application
pods were running as root before the hardening phase.

The objective was to reduce container privileges while
preserving application functionality, HTTP availability
and access to persistent data.

## Security configuration

All application workloads use dedicated ServiceAccounts
and disable automatic ServiceAccount token mounting.

The pod-level security context includes:

- runAsNonRoot: true
- runAsUser: 10001
- runAsGroup: 10001
- seccompProfile.type: RuntimeDefault

The container-level security context includes:

- privileged: false
- allowPrivilegeEscalation: false
- readOnlyRootFilesystem: true
- capabilities.drop: ALL

These settings apply to the Nginx deployment, the storage
deployment, the StatefulSet and the network diagnostic pod.

## Security mechanisms

### Non-root execution

Running application processes with UID and GID 10001
reduces the privileges available inside the container.

The runtime validation checks both the identity returned
by the container and the identity of its main process
through /proc/1/status.

### Linux capabilities

Linux capabilities divide privileged operations into
separate permissions. The application containers do not
require additional capabilities, so all capabilities
are dropped.

The validation checks the inherited, permitted, effective,
bounding and ambient capability sets of PID 1.

### Privilege escalation

The allowPrivilegeEscalation setting is disabled.

The NoNewPrivs field in /proc/1/status is checked to verify
that the main process cannot acquire additional privileges
through mechanisms such as setuid executables.

### Seccomp

The RuntimeDefault Seccomp profile applies the default
system call filtering policy provided by the container
runtime.

A Seccomp value of 2 in /proc/1/status confirms that
filtering is active. This runtime value does not identify
the exact rules of the loaded filter.

### Read-only root filesystem

The container root filesystem is mounted read-only.

Application-specific writable directories are provided
separately when required. This limits modifications to
the container filesystem without preventing normal
application operations.

## Nginx configuration

The original Nginx configuration required writable
directories and used port 80 inside the container.

The hardened configuration uses:

- An unprivileged application identity.
- HTTP port 8080 inside the container.
- A dedicated ConfigMap for nginx.conf.
- An emptyDir volume mounted at /tmp.
- Standard output and standard error for logging.

The Kubernetes Service continues to expose port 80
through its named target port.

The temporary volume provides writable storage for the
Nginx PID file and temporary request-processing files.

The Nginx process is started directly rather than through
the default image entrypoint.

The ConfigMap is mounted using subPath. Configuration
changes require pod replacement to reach existing
containers.

## Persistent storage workloads

The storage deployment and StatefulSet run with UID
and GID 10001.

Their persistent volumes are mounted at /data.

The required directory ownership is 10001:10001,
with directory permissions of 0750. Files created
with umask 027 normally receive permissions of 0640.

Existing volumes were migrated to the required ownership
and permissions before enabling non-root execution.
Reference file hashes remained unchanged after migration.

New installations use the secure-local StorageClass
through the secure Kustomize overlay.

## Network diagnostic pod

The network-client pod runs as a non-root BusyBox
container with no additional Linux capabilities.

It does not require writable application directories
or access to Kubernetes API credentials.

The HTTP continuity script requires this preconfigured
pod rather than creating an unrestricted replacement.

## Automated runtime validation

Run the validation against an explicitly selected cluster:

    KUBE_CONTEXT=kind-production-lab ./scripts/test-security-context.sh

For the temporary validation environment:

    KUBE_CONTEXT=kind-validation-lab ./scripts/test-security-context.sh

The script checks:

- Container and PID 1 UID and GID.
- All five Linux capability sets.
- The NoNewPrivs runtime value.
- The Seccomp runtime mode.
- Absence of the default ServiceAccount token mount.
- Read-only root filesystem.
- Writable application directories where required.
- File creation, content verification and cleanup.
- Persistent volume ownership and permissions.

Each remote validation must finish successfully and
return its expected completion marker.

## Experimental results

Validation period: December 13-14, 2026.

| Workload | Pods | Checks per pod | Total |
|---|---:|---:|---:|
| Nginx | 3 | 16 | 48 |
| Storage deployment | 1 | 18 | 18 |
| StatefulSet | 2 | 18 | 36 |
| Network diagnostic pod | 1 | 13 | 13 |
| Total | 7 | | 115 |

Six successful validation campaigns were completed
across the original and temporary clusters.

The cumulative result was 690 successful runtime
checks out of 690.

The hardened configuration remained operational
after Nginx pod replacement, storage pod replacement
and StatefulSet scaling.

## Negative validation

The validation script was also tested with:

- An incorrect expected UID.
- An incorrect expected GID.
- Incomplete remote command execution.

All three negative campaigns were rejected, covering
21 pod-level failure detections.

The final script also rejects missing Kubernetes
contexts and fails when the selected context does
not exist.

## Limitations

These checks concern the seven application pods.
They do not certify every system or infrastructure
container in the cluster.

The tests cover selected security properties rather
than every possible container escape mechanism.

A read-only root filesystem does not make writable
volumes immutable.

The temporary cluster contains a single Kubernetes
node. Pod replacement tests do not establish
resilience against complete node failure.

Pod Security Admission and network traffic policies
are separate security controls.
EOF