#!/usr/bin/env python3

"""Validate the secure Kubernetes autoscaling infrastructure."""

import json
import subprocess
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]
CONTEXT = "kind-production-lab"
NAMESPACE = "metrics-system"

results = []


def kubectl(*args):
    return subprocess.check_output(
        ["kubectl", "--context", CONTEXT, *args],
        text=True,
        timeout=30,
    )


def get_json(*args):
    return json.loads(kubectl(*args, "-o", "json"))


def check(description, condition):
    results.append(bool(condition))
    print(f"{'PASS' if condition else 'FAIL'}: {description}")


def condition_true(resource, name):
    return any(
        c["type"] == name and c["status"] == "True"
        for c in resource.get("status", {}).get("conditions", [])
    )


print("=== Kubelet TLS ===")

tls = subprocess.run(
    [
        "python3",
        str(ROOT / "scripts/check-kubelet-tls.py"),
        CONTEXT,
    ],
    timeout=90,
)

check("All Kubelet serving certificates verified",
      tls.returncode == 0)


print("\n=== Metrics Server availability ===")

deployment = get_json(
    "-n", NAMESPACE, "get", "deployment", "metrics-server"
)

namespace = get_json("get", "namespace", NAMESPACE)

api_service = get_json(
    "get", "apiservice", "v1beta1.metrics.k8s.io"
)

pods = get_json(
    "-n", NAMESPACE, "get", "pods",
    "-l", "app.kubernetes.io/name=metrics-server"
)["items"]

check("Metrics Server deployment available",
      condition_true(deployment, "Available"))

check("Expected Metrics Server replica count",
      deployment["spec"]["replicas"] == 1
      and deployment["status"].get("readyReplicas") == 1)

check("Metrics Server Pod ready",
      len(pods) == 1
      and condition_true(pods[0], "Ready"))

check("No Metrics Server container restarts",
      bool(pods) and all(
          c["restartCount"] == 0
          for p in pods
          for c in p["status"]["containerStatuses"]
      ))

check("Aggregated Metrics API available",
      condition_true(api_service, "Available"))


print("\n=== Security configuration ===")

spec = deployment["spec"]["template"]["spec"]
container = spec["containers"][0]
security = container["securityContext"]
args = container.get("args", [])

check("Restricted Pod Security Admission",
      namespace["metadata"]["labels"].get(
          "pod-security.kubernetes.io/enforce"
      ) == "restricted")

check("Dedicated Metrics Server ServiceAccount",
      spec["serviceAccountName"] == "metrics-server")

check("Pinned Metrics Server image",
      container["image"].endswith(
          "@sha256:d9862115e7c7881280d3d75ca26bda8ffc0fc213315979575bf23ce9826205c0"
      ))

check("Non-root container",
      security.get("runAsNonRoot") is True
      and security.get("runAsUser") == 1000)

check("Privilege escalation disabled",
      security.get("allowPrivilegeEscalation") is False)

check("Read-only root filesystem",
      security.get("readOnlyRootFilesystem") is True)

check("All Linux capabilities dropped",
      "ALL" in security["capabilities"]["drop"])

check("RuntimeDefault seccomp profile",
      security["seccompProfile"]["type"] == "RuntimeDefault")

check("Host networking disabled",
      not spec.get("hostNetwork", False))

check("Kubelet TLS verification enabled",
      "--kubelet-insecure-tls" not in args
      and any(
          arg.startswith("--kubelet-certificate-authority=")
          for arg in args
      ))

check("Aggregated API TLS verification enabled",
      not api_service["spec"].get("insecureSkipTLSVerify", False)
      and bool(api_service["spec"].get("caBundle")))


print("\n=== Network isolation ===")

expected_policies = list(yaml.safe_load_all(
    subprocess.check_output(
        [
            "python3",
            str(ROOT / "scripts/generate-metrics-server-policy.py"),
            CONTEXT,
        ],
        text=True,
        timeout=30,
    )
))

for expected in expected_policies:
    name = expected["metadata"]["name"]

    actual = get_json(
        "-n", NAMESPACE, "get", "networkpolicy", name
    )

    check(f"Network policy matches topology: {name}",
          actual["spec"] == expected["spec"])


print("\n=== RBAC ===")

identity = (
    "system:serviceaccount:metrics-system:metrics-server"
)


def can_i(verb, resource):
    result = subprocess.run(
        [
            "kubectl", "--context", CONTEXT,
            "auth", "can-i", verb, resource,
            "--as", identity,
            "--all-namespaces",
        ],
        capture_output=True,
        text=True,
        timeout=30,
    )

    answer = result.stdout.strip()

    if answer not in ("yes", "no"):
        raise RuntimeError(result.stderr or answer)

    return answer == "yes"


for resource in [
    "nodes", "nodes/metrics", "pods",
    "namespaces", "configmaps",
]:
    check(f"Authorized read access: {resource}",
          can_i("get", resource))

for verb, resource in [
    ("get", "secrets"),
    ("list", "secrets"),
    ("delete", "pods"),
    ("create", "deployments"),
    ("update", "nodes"),
    ("create", "clusterrolebindings"),
]:
    check(f"Unauthorized access denied: {verb} {resource}",
          not can_i(verb, resource))


print("\n=== Resource metrics ===")

nodes = get_json("get", "nodes")["items"]

node_metrics = json.loads(kubectl(
    "get", "--raw",
    "/apis/metrics.k8s.io/v1beta1/nodes",
))["items"]

check("Metrics available for every node",
      {n["metadata"]["name"] for n in nodes}
      == {n["metadata"]["name"] for n in node_metrics})

pod_metrics = json.loads(kubectl(
    "get", "--raw",
    "/apis/metrics.k8s.io/v1beta1/namespaces/production/pods",
))["items"]

nginx_pods = get_json(
    "-n", "production", "get", "pods", "-l", "app=nginx"
)["items"]

expected_names = {
    p["metadata"]["name"]
    for p in nginx_pods
    if condition_true(p, "Ready")
    and not p["metadata"].get("deletionTimestamp")
}

measured_names = {
    p["metadata"]["name"]
    for p in pod_metrics
    if any(
        c["name"] == "nginx" and "cpu" in c["usage"]
        for c in p["containers"]
    )
}

check("CPU metrics available for ready Nginx Pods",
      bool(expected_names)
      and expected_names.issubset(measured_names))


print("\n=== Horizontal Pod Autoscaler ===")

hpa = get_json("-n", "production", "get", "hpa", "nginx-hpa")

hpa_spec = hpa["spec"]
status = hpa["status"]

check("Correct scaling target",
      hpa_spec["scaleTargetRef"] == {
          "apiVersion": "apps/v1",
          "kind": "Deployment",
          "name": "nginx",
      })

check("Correct replica boundaries",
      hpa_spec["minReplicas"] == 3
      and hpa_spec["maxReplicas"] == 6)

check("Container CPU target configured",
      any(
          m["type"] == "ContainerResource"
          and m["containerResource"]["name"] == "cpu"
          and m["containerResource"]["container"] == "nginx"
          and m["containerResource"]["target"] == {
              "type": "Utilization",
              "averageUtilization": 60,
          }
          for m in hpa_spec["metrics"]
      ))

check("Scale-up behavior configured",
      hpa_spec["behavior"]["scaleUp"][
          "stabilizationWindowSeconds"
      ] == 0
      and any(
          p["type"] == "Pods"
          and p["value"] == 2
          and p["periodSeconds"] == 30
          for p in hpa_spec["behavior"]["scaleUp"]["policies"]
      ))

check("Scale-down behavior configured",
      hpa_spec["behavior"]["scaleDown"][
          "stabilizationWindowSeconds"
      ] == 120
      and any(
          p["type"] == "Pods"
          and p["value"] == 1
          and p["periodSeconds"] == 60
          for p in hpa_spec["behavior"]["scaleDown"]["policies"]
      ))

check("HPA able to scale",
      condition_true(hpa, "AbleToScale"))

check("HPA scaling active",
      condition_true(hpa, "ScalingActive"))

check("Replica count within configured boundaries",
      3 <= status["currentReplicas"] <= 6
      and 3 <= status["desiredReplicas"] <= 6)


print("\n=== Grafana provisioning ===")

configmap = get_json(
    "-n", "monitoring", "get", "configmap",
    "autoscaling-overview-dashboard"
)

local = (
    ROOT / "autoscaling/grafana/dashboards/autoscaling-overview.json"
).read_text()

deployed = configmap["data"]["autoscaling-overview.json"]
dashboard = json.loads(deployed)

check("Dashboard matches local configuration",
      deployed == local)

check("Expected dashboard UID and panel count",
      dashboard["uid"] == "irs-autoscaling-overview"
      and len(dashboard["panels"]) == 14)

check("Expected dashboard query count",
      sum(len(p["targets"]) for p in dashboard["panels"]) == 19)


print("\n=== Autoscaling validation summary ===")

passed = sum(results)
total = len(results)

print(f"Checks passed: {passed}/{total}")

if passed != total:
    raise SystemExit("FAIL: Autoscaling validation failed.")

print("PASS: Autoscaling infrastructure validated.")
