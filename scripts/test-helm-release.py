#!/usr/bin/env python3
"""Validate a deployed hardened Nginx Helm release."""

import argparse
import json
import subprocess
import sys
from pathlib import Path


parser = argparse.ArgumentParser(
    description=__doc__
)

parser.add_argument(
    "--context",
    default="kind-production-lab"
)
parser.add_argument(
    "--namespace",
    default="helm-validation"
)
parser.add_argument(
    "--release",
    default="nginx-lab"
)
parser.add_argument(
    "--expected-replicas",
    type=int,
    default=5
)
parser.add_argument(
    "--expected-port",
    type=int,
    default=8080
)
parser.add_argument(
    "--expected-version",
    default="0.1.2"
)

args = parser.parse_args()

ROOT = Path(__file__).resolve().parents[1]
CHART = ROOT / "charts" / "secure-nginx"

NAME = f"{args.release}-secure-nginx"
SELECTOR = f"app.kubernetes.io/instance={args.release}"

KUBE = [
    "kubectl",
    "--context", args.context,
    "--namespace", args.namespace,
]

HELM = [
    "helm",
    "--kube-context", args.context,
    "--namespace", args.namespace,
]

passed = 0
failed = 0


def run(command, timeout=30):
    return subprocess.run(
        command,
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def read_json(command):
    result = run(command)

    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip())

    return json.loads(result.stdout)


def check(description, condition):
    global passed, failed

    if condition:
        passed += 1
        print(f"PASS: {description}", flush=True)
    else:
        failed += 1
        print(f"FAIL: {description}", flush=True)


def pod_exec(pod, *command):
    return run(
        KUBE + ["exec", pod, "--", *command]
    )


def validate():
    print("\n=== Static chart validation ===")

    lint = run([
        "helm", "lint", str(CHART), "--strict"
    ])

    check(
        "Helm lint succeeds",
        lint.returncode == 0
    )

    rendered = run([
        "helm", "template",
        args.release, str(CHART),
        "--namespace", args.namespace,
        "--set",
        f"replicaCount={args.expected_replicas}",
        "--set",
        f"containerPort={args.expected_port}",
    ])

    check(
        "Helm template succeeds",
        rendered.returncode == 0
    )

    print("\n=== Helm release validation ===")

    release = read_json(
        HELM + [
            "status", args.release,
            "-o", "json"
        ]
    )

    check(
        "Release is deployed",
        release["info"]["status"] == "deployed"
    )

    releases = read_json(
        HELM + ["list", "-o", "json"]
    )

    installed = next(
        (
            item for item in releases
            if item.get("name") == args.release
            and item.get("namespace") == args.namespace
        ),
        None
    )

    if installed is None:
        raise RuntimeError(
            "Expected Helm release not found"
        )

    chart_name = installed.get("chart", "")

    check(
        "Expected chart version",
        chart_name ==
        f"secure-nginx-{args.expected_version}"
    )

    values = read_json(
        HELM + [
            "get", "values", args.release,
            "--all", "-o", "json"
        ]
    )

    check(
        "Expected Helm replica count",
        values["replicaCount"] ==
        args.expected_replicas
    )

    check(
        "Expected Helm container port",
        values["containerPort"] ==
        args.expected_port
    )

    print("\n=== Deployment validation ===")

    deployment = read_json(
        KUBE + [
            "get", "deployment", NAME,
            "-o", "json"
        ]
    )

    spec = deployment["spec"]
    status = deployment["status"]
    template = spec["template"]
    pod_spec = template["spec"]
    container = pod_spec["containers"][0]

    check(
        "Expected deployment replica count",
        spec["replicas"] ==
        args.expected_replicas
    )

    check(
        "All replicas are ready",
        status.get("readyReplicas", 0) ==
        args.expected_replicas
    )

    check(
        "All replicas are available",
        status.get("availableReplicas", 0) ==
        args.expected_replicas
    )

    check(
        "All replicas are up to date",
        status.get("updatedReplicas", 0) ==
        args.expected_replicas
    )

    strategy = spec["strategy"]

    check(
        "RollingUpdate strategy enabled",
        strategy["type"] == "RollingUpdate"
    )

    check(
        "Zero unavailable replicas configured",
        strategy["rollingUpdate"][
            "maxUnavailable"
        ] == 0
    )

    check(
        "Maximum surge is one replica",
        strategy["rollingUpdate"][
            "maxSurge"
        ] == 1
    )

    check(
        "Minimum readiness duration is 10 seconds",
        spec.get("minReadySeconds") == 10
    )

    check(
        "Termination grace period is 30 seconds",
        pod_spec.get(
            "terminationGracePeriodSeconds"
        ) == 30
    )

    check(
        "PreStop delay is five seconds",
        container.get("lifecycle", {})
        .get("preStop", {})
        .get("exec", {})
        .get("command") == ["sleep", "5"]
    )

    check(
        "Configuration checksum is present",
        len(
            template["metadata"]
            .get("annotations", {})
            .get("checksum/config", "")
        ) == 64
    )

    print("\n=== Security validation ===")

    pod_security = pod_spec["securityContext"]
    security = container["securityContext"]

    check(
        "Non-root execution required",
        pod_security.get("runAsNonRoot") is True
    )

    check(
        "Expected user and group IDs",
        pod_security.get("runAsUser") == 10001
        and pod_security.get("runAsGroup") == 10001
    )

    check(
        "RuntimeDefault seccomp enabled",
        pod_security.get("seccompProfile", {})
        .get("type") == "RuntimeDefault"
    )

    check(
        "Privilege escalation disabled",
        security.get(
            "allowPrivilegeEscalation"
        ) is False
    )

    check(
        "Privileged container disabled",
        security.get("privileged") is False
    )

    check(
        "Root filesystem is read-only",
        security.get(
            "readOnlyRootFilesystem"
        ) is True
    )

    check(
        "All Linux capabilities dropped",
        "ALL" in security.get(
            "capabilities", {}
        ).get("drop", [])
    )

    check(
        "ServiceAccount token mounting disabled",
        pod_spec.get(
            "automountServiceAccountToken"
        ) is False
    )

    check(
        "Dedicated ServiceAccount configured",
        pod_spec.get("serviceAccountName") == NAME
    )

    print("\n=== Network validation ===")

    service = read_json(
        KUBE + [
            "get", "service", NAME,
            "-o", "json"
        ]
    )

    check(
        "ClusterIP service configured",
        service["spec"]["type"] == "ClusterIP"
    )

    port = service["spec"]["ports"][0]

    check(
        "Service exposes port 80",
        port["port"] == 80
    )

    check(
        "Service uses named target port",
        port["targetPort"] == "http"
    )

    check(
        "Container uses expected named port",
        any(
            p["name"] == "http"
            and p["containerPort"] ==
            args.expected_port
            for p in container["ports"]
        )
    )

    policy = read_json(
        KUBE + [
            "get", "networkpolicy",
            f"{NAME}-network",
            "-o", "json"
        ]
    )

    policy_spec = policy["spec"]

    ingress_ports = [
        p.get("port")
        for rule in policy_spec.get("ingress", [])
        for p in rule.get("ports", [])
    ]

    check(
        "NetworkPolicy uses named HTTP port",
        bool(ingress_ports)
        and all(p == "http" for p in ingress_ports)
    )

    check(
        "Ingress and egress isolation enabled",
        set(policy_spec["policyTypes"]) ==
        {"Ingress", "Egress"}
    )

    check(
        "No outbound traffic explicitly allowed",
        not policy_spec.get("egress")
    )

    slices = read_json(
        KUBE + [
            "get", "endpointslices",
            "-l",
            f"kubernetes.io/service-name={NAME}",
            "-o", "json"
        ]
    )["items"]

    ready_endpoints = [
        (endpoint, item)
        for item in slices
        for endpoint in item["endpoints"]
        if endpoint.get("conditions", {})
        .get("ready") is True
    ]

    check(
        "Expected number of ready endpoints",
        len(ready_endpoints) ==
        args.expected_replicas
    )

    check(
        "Ready endpoints use expected port",
        bool(ready_endpoints)
        and all(
            any(
                p.get("port") ==
                args.expected_port
                for p in item["ports"]
            )
            for _, item in ready_endpoints
        )
    )

    print("\n=== Runtime pod validation ===")

    pods = read_json(
        KUBE + [
            "get", "pods",
            "-l", SELECTOR,
            "-o", "json"
        ]
    )["items"]

    active_pods = [
        pod for pod in pods
        if not pod["metadata"].get(
            "deletionTimestamp"
        )
    ]

    check(
        "Expected number of active pods",
        len(active_pods) ==
        args.expected_replicas
    )

    for pod in active_pods:
        name = pod["metadata"]["name"]

        check(
            f"{name}: Running and Ready",
            pod["status"]["phase"] == "Running"
            and any(
                c["type"] == "Ready"
                and c["status"] == "True"
                for c in pod["status"]
                .get("conditions", [])
            )
        )

        uid = pod_exec(name, "id", "-u")

        check(
            f"{name}: runtime UID is 10001",
            uid.returncode == 0
            and uid.stdout.strip() == "10001"
        )

        config = pod_exec(
            name, "cat", "/etc/nginx/nginx.conf"
        )

        check(
            f"{name}: expected Nginx listen port",
            config.returncode == 0
            and f"listen {args.expected_port};"
            in config.stdout
        )

        token = pod_exec(
            name, "sh", "-c",
            "test ! -e "
            "/var/run/secrets/kubernetes.io/"
            "serviceaccount/token"
        )

        check(
            f"{name}: no mounted API token",
            token.returncode == 0
        )

    print("\n=== HTTP access validation ===")

    url = (
        f"http://{NAME}.{args.namespace}"
        ".svc.cluster.local"
    )

    allowed = pod_exec(
        "helm-authorized-client",
        "wget", "-T", "5", "-O", "-", url
    )

    check(
        "Authorized client can access Nginx",
        allowed.returncode == 0
        and "Welcome to nginx!" in allowed.stdout
    )

    control = pod_exec(
        "helm-unauthorized-client",
        "wget", "--help"
    )

    check(
        "Unauthorized test client has working wget",
        "wget" in (
            control.stdout + control.stderr
        ).lower()
    )

    ip = service["spec"]["clusterIP"]

    denied = pod_exec(
        "helm-unauthorized-client",
        "wget", "-T", "5",
        "-O", "/dev/null", f"http://{ip}"
    )

    check(
        "Unauthorized HTTP access is blocked",
        denied.returncode != 0
        and "timed out" in denied.stderr.lower()
    )


if __name__ == "__main__":
    print("Secure Nginx Helm release validation")
    print(f"Context: {args.context}")
    print(f"Namespace: {args.namespace}")
    print(f"Release: {args.release}")

    try:
        validate()

    except (
        RuntimeError,
        KeyError,
        ValueError,
        IndexError,
        OSError,
        subprocess.TimeoutExpired,
    ) as error:
        check(f"Validation execution: {error}", False)

    print("\n=== Validation summary ===")
    print(f"Passed checks: {passed}")
    print(f"Failed checks: {failed}")
    print(f"Total checks: {passed + failed}")

    sys.exit(0 if failed == 0 else 1)
