#!/usr/bin/env python3

"""Validate the centralized Kubernetes logging infrastructure."""

import json
import subprocess
import time
import urllib.parse
import urllib.request
from pathlib import Path

CONTEXT = "kind-production-lab"
NAMESPACE = "logging"

LOKI = "http://127.0.0.1:3100"

ROOT = Path(__file__).resolve().parents[1]

NAMESPACES = {
    "production",
    "helm-validation",
    "traefik",
    "monitoring",
}

checks = []


def kubectl(*args):
    return subprocess.check_output(
        ["kubectl", "--context", CONTEXT, *args],
        text=True,
        timeout=30,
    )


def kube_json(*args):
    return json.loads(kubectl(*args, "-o", "json"))


def request(path, params=None):
    url = LOKI + path

    if params:
        url += "?" + urllib.parse.urlencode(params)

    with urllib.request.urlopen(url, timeout=30) as response:
        return response.read().decode()


def api(path, params=None):
    result = json.loads(request(path, params))

    if result.get("status") != "success":
        raise RuntimeError(result)

    return result["data"]


def check(name, condition):
    success = bool(condition)

    checks.append(success)

    print(
        f'{"PASS" if success else "FAIL"}: {name}'
    )


def can_i(verb, resource, namespace, expected):
    result = subprocess.run(
        [
            "kubectl", "--context", CONTEXT,
            "auth", "can-i", verb, resource,
            "--as=system:serviceaccount:logging:alloy",
            "-n", namespace,
        ],
        capture_output=True,
        text=True,
        timeout=30,
    )

    return (
        result.stdout.strip() == ("yes" if expected else "no")
        and result.returncode == (0 if expected else 1)
    )


def main():
    print("=== Workload availability ===")

    loki = kube_json(
        "-n", NAMESPACE, "get", "statefulset", "loki"
    )

    alloy = kube_json(
        "-n", NAMESPACE, "get", "deployment", "alloy"
    )

    check(
        "Loki StatefulSet available",
        loki["status"].get("readyReplicas") == 1
        and loki["spec"]["replicas"] == 1,
    )

    check(
        "Alloy Deployment available",
        alloy["status"].get("availableReplicas") == 1
        and alloy["spec"]["replicas"] == 1,
    )

    check(
        "Loki HTTP readiness",
        request("/ready").strip() == "ready",
    )

    version = json.loads(
        request("/loki/api/v1/status/buildinfo")
    )

    check(
        "Expected Loki version",
        version["version"] == "3.7.11",
    )

    pods = kube_json("-n", NAMESPACE, "get", "pods")["items"]

    active_pods = [
        pod for pod in pods
        if pod["metadata"]["labels"].get(
            "app.kubernetes.io/name"
        ) in {"loki", "alloy"}
    ]

    check(
        "Both logging Pods running",
        len(active_pods) == 2
        and all(
            pod["status"]["phase"] == "Running"
            for pod in active_pods
        ),
    )

    check(
        "No container restarts",
        len(active_pods) == 2
        and all(
            container["restartCount"] == 0
            for pod in active_pods
            for container in pod["status"]["containerStatuses"]
        ),
    )

    print("\n=== Storage and security ===")

    pvc = kube_json(
        "-n", NAMESPACE, "get", "pvc", "storage-loki-0"
    )

    check(
        "Loki persistent storage bound",
        pvc["status"]["phase"] == "Bound"
        and pvc["spec"]["resources"]["requests"]["storage"] == "5Gi",
    )

    namespace = kube_json("get", "namespace", NAMESPACE)

    check(
        "Restricted Pod Security Admission",
        namespace["metadata"]["labels"].get(
            "pod-security.kubernetes.io/enforce"
        ) == "restricted",
    )

    policies = kube_json(
        "-n", NAMESPACE, "get", "networkpolicies"
    )

    names = {
        item["metadata"]["name"]
        for item in policies["items"]
    }

    check(
        "Required NetworkPolicies present",
        {
            "default-deny-all",
            "loki-network",
            "alloy-network",
        }.issubset(names),
    )

    loki_spec = loki["spec"]["template"]["spec"]
    alloy_spec = alloy["spec"]["template"]["spec"]

    check(
        "Loki API token disabled",
        loki_spec.get("automountServiceAccountToken") is False,
    )

    check(
        "Alloy dedicated ServiceAccount",
        alloy_spec["serviceAccountName"] == "alloy",
    )

    check(
        "Alloy authorized log access",
        all(
            can_i("get", "pods/log", ns, True)
            for ns in NAMESPACES
        ),
    )

    check(
        "Alloy sensitive resource access denied",
        all(
            can_i("get", resource, ns, False)
            for ns in NAMESPACES
            for resource in ("secrets", "configmaps")
        ),
    )

    check(
        "Alloy excluded namespaces denied",
        all(
            can_i("get", "pods/log", ns, False)
            for ns in (
                "secret-validation",
                "kube-system",
                "logging",
            )
        ),
    )

    print("\n=== Log collection ===")

    end = time.time_ns()
    start = end - 900 * 10**9

    labels = api(
        "/loki/api/v1/labels",
        {"start": start, "end": end},
    )

    check(
        "Required Loki labels available",
        {
            "cluster", "namespace", "pod",
            "container", "node", "job",
        }.issubset(labels),
    )

    namespaces = api(
        "/loki/api/v1/label/namespace/values",
        {"start": start, "end": end},
    )

    check(
        "Only authorized namespaces collected",
        set(namespaces) == NAMESPACES,
    )

    collected = set()

    for ns in sorted(NAMESPACES):
        data = api(
            "/loki/api/v1/query_range",
            {
                "query": (
                    '{namespace="' + ns +
                    '",job="kubernetes-pods"}'
                ),
                "start": start,
                "end": end,
                "limit": 10,
            },
        )

        entries = sum(
            len(stream["values"])
            for stream in data["result"]
        )

        print(f"  {ns}: {entries} log entries")

        if entries:
            collected.add(ns)

    check(
        "Recent logs from all four namespaces",
        collected == NAMESPACES,
    )

    print("\n=== Grafana provisioning ===")

    datasource = kube_json(
        "-n", "monitoring",
        "get", "configmap", "loki-datasource",
    )

    check(
        "Loki datasource ConfigMap available",
        "uid: loki" in datasource["data"]["loki.yaml"],
    )

    dashboard = kube_json(
        "-n", "monitoring",
        "get", "configmap", "centralized-logging-dashboard",
    )

    remote = json.loads(
        dashboard["data"]["centralized-logging.json"]
    )

    local = json.loads(
        (
            ROOT / "logging/grafana/dashboards/"
            "centralized-logging.json"
        ).read_text()
    )

    check(
        "Provisioned dashboard matches Git configuration",
        remote == local,
    )

    check(
        "Expected dashboard UID and panel count",
        remote["uid"] == "irs-centralized-logging"
        and len(remote["panels"]) == 12,
    )

    print("\n=== Logging validation summary ===")

    passed = sum(checks)

    print(f"Checks passed: {passed}/{len(checks)}")

    if not all(checks):
        raise SystemExit("FAIL: Logging validation failed.")

    print("PASS: Logging infrastructure validated.")


if __name__ == "__main__":
    main()
