#!/usr/bin/env bash

set -euo pipefail

CONTEXT="${KUBE_CONTEXT:?ERROR: Set KUBE_CONTEXT explicitly}"
NAMESPACE="${KUBE_NAMESPACE:-production}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

command -v kubectl >/dev/null
command -v python3 >/dev/null

python3 - "$CONTEXT" "$NAMESPACE" "$ROOT_DIR" <<'PYTHON'
import copy
import json
import subprocess
import sys
import uuid
from pathlib import Path

context, namespace, root_dir = sys.argv[1:]
version = "v1.37"
policy = f"restricted:{version}"
run_id = uuid.uuid4().hex[:8]

kubectl = [
    "kubectl",
    "--context", context,
    "--request-timeout=30s",
    "-n", namespace,
]

passed = 0
failed = 0


def run(args, data=None):
    return subprocess.run(
        kubectl + args,
        input=data,
        capture_output=True,
        text=True,
        timeout=45,
    )


def require(args):
    result = run(args)

    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip())

    return result.stdout


def check(name, condition):
    global passed, failed

    if condition:
        print(f"PASS: {name}")
        passed += 1
    else:
        print(f"FAIL: {name}")
        failed += 1


def snapshot():
    resources = json.loads(
        require(["get", "pods,pvc", "-o", "json"])
    )

    return sorted(
        (
            item["kind"],
            item["metadata"]["name"],
            item["metadata"]["uid"],
        )
        for item in resources["items"]
    )


print("Starting Pod Security Admission validation.")
print(f"Context: {context}")
print(f"Namespace: {namespace}")
print(f"Expected policy: {policy}")

try:
    require(["get", "nodes"])

    namespace_data = json.loads(
        require(["get", "namespace", namespace, "-o", "json"])
    )

    labels = namespace_data["metadata"].get("labels", {})

    print("\nChecking namespace security policy.")

    for mode in ("enforce", "warn", "audit"):
        key = f"pod-security.kubernetes.io/{mode}"

        check(
            f"{mode}=restricted",
            labels.get(key) == "restricted",
        )

        check(
            f"{mode}-version={version}",
            labels.get(f"{key}-version") == version,
        )

    if failed:
        raise RuntimeError(
            "Namespace policy does not match expectations."
        )

    before = snapshot()

    manifest = (
        Path(root_dir)
        / "security"
        / "psa-compliant-test.yaml"
    )

    base = json.loads(
        require([
            "create",
            "--dry-run=client",
            "-f", str(manifest),
            "-o", "json",
        ])
    )

    def build_pod(name):
        pod = copy.deepcopy(base)

        pod["metadata"] = {
            "name": f"psa-{name}-{run_id}",
            "namespace": namespace,
        }

        return pod

    def admit(pod):
        return run(
            ["create", "--dry-run=server", "-f", "-"],
            json.dumps(pod),
        )

    def container_security(pod):
        return pod["spec"]["containers"][0]["securityContext"]

    print("\nChecking compliant Pod admission.")

    result = admit(build_pod("compliant"))

    check(
        "Compliant Pod accepted",
        result.returncode == 0
        and "server dry run" in result.stdout
        and "Warning:" not in result.stderr,
    )

    if result.returncode != 0:
        print(result.stderr.strip())

    def missing_security(pod):
        pod["spec"].pop("securityContext", None)
        pod["spec"]["containers"][0].pop(
            "securityContext", None
        )

    def privileged(pod):
        security = container_security(pod)
        security["privileged"] = True
        security["allowPrivilegeEscalation"] = True

    def root_user(pod):
        pod["spec"]["securityContext"]["runAsUser"] = 0

    def privilege_escalation(pod):
        container_security(pod)[
            "allowPrivilegeEscalation"
        ] = True

    def additional_capabilities(pod):
        container_security(pod)["capabilities"][
            "add"
        ] = ["SYS_ADMIN"]

    def unconfined_seccomp(pod):
        pod["spec"]["securityContext"]["seccompProfile"] = {
            "type": "Unconfined"
        }

    def host_network(pod):
        pod["spec"]["hostNetwork"] = True

    tests = [
        (
            "missing-security",
            missing_security,
            (
                "allowPrivilegeEscalation",
                "capabilities",
                "runAsNonRoot",
                "seccompProfile",
            ),
        ),
        (
            "privileged",
            privileged,
            ("securityContext.privileged=true",),
        ),
        (
            "root-user",
            root_user,
            ("runAsUser=0",),
        ),
        (
            "privilege-escalation",
            privilege_escalation,
            ("allowPrivilegeEscalation",),
        ),
        (
            "additional-capabilities",
            additional_capabilities,
            ("capabilities", "SYS_ADMIN"),
        ),
        (
            "unconfined-seccomp",
            unconfined_seccomp,
            ("seccompProfile", "Unconfined"),
        ),
        (
            "host-network",
            host_network,
            ("hostNetwork=true",),
        ),
    ]

    print("\nChecking non-compliant Pod rejection.")

    for name, modify, expected in tests:
        pod = build_pod(name)
        modify(pod)

        result = admit(pod)
        output = result.stdout + result.stderr

        rejected = (
            result.returncode != 0
            and "Forbidden" in output
            and f'violates PodSecurity "{policy}"' in output
            and all(
                message.lower() in output.lower()
                for message in expected
            )
        )

        check(f"{name} rejected by PSA", rejected)

        if not rejected:
            print(output.strip())

    print("\nChecking resource preservation.")

    after = snapshot()

    check(
        "Existing Pod and PVC identities preserved",
        before == after,
    )

except (
    RuntimeError,
    OSError,
    ValueError,
    KeyError,
    subprocess.SubprocessError,
) as error:
    print(f"ERROR: {error}", file=sys.stderr)
    raise SystemExit(1)

print("\nPSA validation summary:")
print(f"Passed checks: {passed}")
print(f"Failed checks: {failed}")
print(f"Total checks: {passed + failed}")

if failed:
    print("Pod Security Admission validation failed.")
    raise SystemExit(1)

print("Pod Security Admission validation passed.")
PYTHON
