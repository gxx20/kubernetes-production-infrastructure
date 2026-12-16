#!/usr/bin/env python3

"""Validate the GitOps infrastructure and security boundaries."""

import json
import subprocess
import urllib.parse
from pathlib import Path

import yaml


CONTEXT = "kind-production-lab"
NAMESPACE = "argocd"
WORKLOAD_NAMESPACE = "gitops-validation"

CONTROLLER = (
    "system:serviceaccount:argocd:"
    "argocd-application-controller"
)

SERVER = "system:serviceaccount:argocd:argocd-server"

ROOT = Path(__file__).resolve().parent.parent

checks = []


def kube(*args):
    return subprocess.check_output(
        ["kubectl", "--context", CONTEXT,
         "--request-timeout=20s", *args],
        text=True,
    ).strip()


def get(namespace, resource, name=None):
    args = ["-n", namespace, "get", resource]

    if name:
        args.append(name)

    return json.loads(kube(*args, "-o", "json"))


def check(name, condition):
    checks.append(bool(condition))
    print(f"{'PASS' if condition else 'FAIL'}: {name}")


def section(title):
    print(f"\n=== {title} ===")


def can_i(identity, verb, resource, namespace, expected):
    result = subprocess.run(
        [
            "kubectl", "--context", CONTEXT,
            "auth", "can-i", verb, resource,
            "--as", identity,
            "-n", namespace,
        ],
        capture_output=True,
        text=True,
    )

    actual = result.stdout.strip()

    return actual == ("yes" if expected else "no")


def prometheus(query):
    path = (
        "/api/v1/namespaces/monitoring/services/"
        "monitoring-kube-prometheus-prometheus:9090/proxy"
        "/api/v1/query?"
        + urllib.parse.urlencode({"query": query})
    )

    data = json.loads(kube("get", "--raw", path))

    if data["status"] != "success":
        raise RuntimeError(f"Prometheus query failed: {query}")

    return data["data"]["result"]


def main():
    section("Argo CD availability")

    controller = get(
        NAMESPACE, "statefulset",
        "argocd-application-controller"
    )

    check(
        "Application Controller available",
        controller["status"].get("readyReplicas", 0) == 1
    )

    for component in ["server", "repo-server", "redis"]:
        deployment = get(
            NAMESPACE, "deployment", f"argocd-{component}"
        )

        check(
            f"{component} deployment available",
            deployment["status"].get("availableReplicas", 0) == 1
        )

    pods = [
        pod for pod in get(NAMESPACE, "pods")["items"]
        if pod["status"]["phase"] == "Running"
    ]

    check("Four active Argo CD Pods", len(pods) == 4)

    check(
        "All active containers ready",
        all(
            status["ready"]
            for pod in pods
            for status in pod["status"]["containerStatuses"]
        )
    )

    check(
        "No active container restarts",
        all(
            status["restartCount"] == 0
            for pod in pods
            for status in pod["status"]["containerStatuses"]
        )
    )

    section("GitOps application")

    application = get(
        NAMESPACE, "application",
        "gitops-nginx-validation"
    )

    spec = application["spec"]
    status = application["status"]

    check(
        "Application synchronized",
        status["sync"]["status"] == "Synced"
    )

    check(
        "Application healthy",
        status["health"]["status"] == "Healthy"
    )

    check(
        "No comparison or synchronization errors",
        not any(
            condition["type"].endswith("Error")
            for condition in status.get("conditions", [])
        )
    )

    automated = spec["syncPolicy"]["automated"]

    check(
        "Automated synchronization enabled",
        automated.get("enabled", True)
    )

    check("Self-healing enabled", automated["selfHeal"])

    check("Automated pruning enabled", automated["prune"])

    check(
        "Empty application protection enabled",
        not automated.get("allowEmpty", False)
    )

    check(
        "Restricted destination namespace",
        spec["destination"]["namespace"] == WORKLOAD_NAMESPACE
    )

    check(
        "Expected AppProject",
        spec["project"] == "infrastructure-validation"
    )

    check(
        "Expected private Git repository",
        spec["source"]["repoURL"]
        == "git@github.com:gxx20/"
           "kubernetes-production-infrastructure.git"
    )

    section("Application workload")

    nginx = get(
        WORKLOAD_NAMESPACE, "deployment", "gitops-nginx"
    )

    replicas = nginx["spec"]["replicas"]

    check(
        "Nginx replicas within HPA boundaries",
        2 <= replicas <= 4
    )

    check(
        "All desired Nginx replicas available",
        nginx["status"].get("availableReplicas", 0)
        == replicas
    )

    nginx_pods = [
        pod for pod in get(
            WORKLOAD_NAMESPACE, "pods"
        )["items"]
        if pod["metadata"].get("labels", {}).get("app")
        == "gitops-nginx"
        and pod["status"]["phase"] == "Running"
        and not pod["metadata"].get("deletionTimestamp")
    ]

    responses = []

    for pod in nginx_pods:
        response = kube(
            "-n", WORKLOAD_NAMESPACE,
            "exec", pod["metadata"]["name"],
            "--", "wget", "-qO-",
            "http://127.0.0.1:8080/"
        )

        responses.append(response)

    check(
        "All Nginx instances return expected content",
        len(responses) == replicas
        and all(
            response == "GitOps infrastructure validation v1"
            for response in responses
        )
    )

    section("HPA compatibility")

    hpa = get(
        WORKLOAD_NAMESPACE,
        "hpa", "gitops-nginx-hpa"
    )

    check(
        "Correct HPA replica boundaries",
        hpa["spec"]["minReplicas"] == 2
        and hpa["spec"]["maxReplicas"] == 4
    )

    check(
        "HPA scaling active",
        any(
            condition["type"] == "ScalingActive"
            and condition["status"] == "True"
            for condition in hpa["status"]["conditions"]
        )
    )

    check(
        "HPA replica differences ignored",
        any(
            item.get("name") == "gitops-nginx"
            and item.get("namespace") == WORKLOAD_NAMESPACE
            and item.get("kind") == "Deployment"
            and "/spec/replicas"
            in item.get("jsonPointers", [])
            for item in spec.get("ignoreDifferences", [])
        )
    )

    check(
        "Replica ownership respected during synchronization",
        "RespectIgnoreDifferences=true"
        in spec["syncPolicy"]["syncOptions"]
    )

    section("Security configuration")

    for namespace in [NAMESPACE, WORKLOAD_NAMESPACE]:
        resource = json.loads(
            kube("get", "namespace", namespace, "-o", "json")
        )

        check(
            f"Restricted PSA: {namespace}",
            resource["metadata"]["labels"].get(
                "pod-security.kubernetes.io/enforce"
            ) == "restricted"
        )

    config = get(NAMESPACE, "configmap", "argocd-cm")

    check(
        "Strict RBAC-aware resource discovery",
        config["data"].get("resource.respectRBAC") == "strict"
    )

    check(
        "Anonymous access disabled",
        config["data"].get("users.anonymous.enabled") == "false"
    )

    check(
        "Web terminal disabled",
        config["data"].get("exec.enabled") == "false"
    )

    params = get(
        NAMESPACE, "configmap", "argocd-cmd-params-cm"
    )

    check(
        "Argo CD server TLS enabled",
        params["data"].get("server.insecure") == "false"
    )

    containers = [
        container
        for pod in pods
        for container in pod["spec"]["containers"]
    ]

    check(
        "Container images pinned by digest",
        all("@sha256:" in c["image"] for c in containers)
    )

    check(
        "Non-root Argo CD Pods",
        all(
            pod["spec"]["securityContext"].get(
                "runAsNonRoot"
            ) is True
            for pod in pods
        )
    )

    check(
        "Privilege escalation disabled",
        all(
            c["securityContext"].get(
                "allowPrivilegeEscalation"
            ) is False
            for c in containers
        )
    )

    check(
        "Read-only container filesystems",
        all(
            c["securityContext"].get(
                "readOnlyRootFilesystem"
            ) is True
            for c in containers
        )
    )

    check(
        "All Linux capabilities dropped",
        all(
            "ALL" in c["securityContext"]
            .get("capabilities", {}).get("drop", [])
            for c in containers
        )
    )

    check(
        "RuntimeDefault seccomp enabled",
        all(
            pod["spec"]["securityContext"]
            .get("seccompProfile", {}).get("type")
            == "RuntimeDefault"
            for pod in pods
        )
    )

    section("RBAC boundaries")

    permissions = [
        (CONTROLLER, "create", "deployments",
         WORKLOAD_NAMESPACE, True),
        (CONTROLLER, "delete", "configmaps",
         WORKLOAD_NAMESPACE, True),
        (CONTROLLER, "get", "secrets",
         WORKLOAD_NAMESPACE, False),
        (CONTROLLER, "create", "deployments",
         "production", False),
        (CONTROLLER, "get", "secrets",
         "production", False),
        (CONTROLLER, "create", "clusterrolebindings",
         WORKLOAD_NAMESPACE, False),
        (SERVER, "get", "pods",
         WORKLOAD_NAMESPACE, True),
        (SERVER, "create", "deployments",
         WORKLOAD_NAMESPACE, False),
        (SERVER, "get", "secrets",
         "production", False),
    ]

    for identity, verb, resource, namespace, expected in permissions:
        check(
            f"{identity.split(':')[-1]}: "
            f"{verb} {resource} in {namespace} "
            f"({'allowed' if expected else 'denied'})",
            can_i(identity, verb, resource, namespace, expected)
        )

    section("Additional security hardening")

    default_project = get(
        NAMESPACE, "appproject", "default"
    )["spec"]

    check(
        "Default project denies all source repositories",
        default_project.get("sourceRepos") == []
    )

    check(
        "Default project denies all destinations",
        default_project.get("destinations") == []
    )

    check(
        "Default project denies all resource types",
        default_project.get("clusterResourceWhitelist") == []
        and any(
            item.get("group") == "*"
            and item.get("kind") == "*"
            for item in default_project.get(
                "namespaceResourceBlacklist", []
            )
        )
    )

    applicationset = get(
        NAMESPACE, "deployment",
        "argocd-applicationset-controller"
    )

    check(
        "ApplicationSet controller disabled",
        applicationset["spec"]["replicas"] == 0
    )

    applicationset_identity = (
        "system:serviceaccount:argocd:"
        "argocd-applicationset-controller"
    )

    check(
        "ApplicationSet secret access denied",
        can_i(
            applicationset_identity,
            "get", "secrets", NAMESPACE, False
        )
    )

    check(
        "ApplicationSet application creation denied",
        can_i(
            applicationset_identity,
            "create", "applications.argoproj.io",
            NAMESPACE, False
        )
    )

    secrets = kube(
        "-n", NAMESPACE, "get", "secrets", "-o", "name"
    ).splitlines()

    check(
        "Initial administrator secret removed",
        "secret/argocd-initial-admin-secret" not in secrets
    )

    section("Network isolation")

    policies = {
        item["metadata"]["name"]: item
        for item in get(
            NAMESPACE, "networkpolicy"
        )["items"]
    }

    expected_policies = {
        "default-deny-all",
        "application-controller-network",
        "server-network",
        "repo-server-network",
        "redis-network",
        "redis-secret-init-network",
        "repo-server-github-egress",
        "allow-application-controller-metrics-ingress",
        "allow-server-metrics-ingress",
        "allow-repo-server-metrics-ingress",
    }

    check(
        "Expected Argo CD NetworkPolicies",
        expected_policies == set(policies)
    )

    deny = policies["default-deny-all"]["spec"]

    check(
        "Default-deny ingress and egress",
        not deny.get("ingress")
        and not deny.get("egress")
        and deny["podSelector"] == {}
        and set(deny["policyTypes"]) == {"Ingress", "Egress"}
    )

    github = policies["repo-server-github-egress"]["spec"]

    check(
        "GitHub SSH egress restricted to repository server",
        github["podSelector"]["matchLabels"].get(
            "app.kubernetes.io/name"
        ) == "argocd-repo-server"
        and all(
            port["port"] == 22
            and port["protocol"] == "TCP"
            for rule in github["egress"]
            for port in rule["ports"]
        )
    )

    section("Prometheus and Grafana")

    targets = prometheus('up{namespace="argocd"}')

    check(
        "Three Argo CD monitoring targets",
        len(targets) == 3
    )

    check(
        "All Argo CD targets UP",
        len(targets) == 3
        and all(float(t["value"][1]) == 1 for t in targets)
    )

    apps = prometheus(
        'argocd_app_info{'
        'name="gitops-nginx-validation",'
        'sync_status="Synced",'
        'health_status="Healthy"}'
    )

    check(
        "Application health metrics available",
        len(apps) == 1
        and float(apps[0]["value"][1]) == 1
    )

    dashboard = get(
        "monitoring", "configmap",
        "gitops-overview-dashboard"
    )

    local = json.loads(
        (ROOT / "gitops/monitoring/dashboards/"
         "gitops-overview.json").read_text()
    )

    provisioned = json.loads(
        dashboard["data"]["gitops-overview.json"]
    )

    check(
        "Provisioned dashboard matches repository",
        provisioned == local
    )

    check(
        "Expected dashboard UID and panel count",
        local["uid"] == "irs-gitops-overview"
        and len(local["panels"]) == 18
    )

    check(
        "Expected dashboard query count",
        sum(len(p["targets"]) for p in local["panels"]) == 19
    )

    section("GitOps validation summary")

    print(f"Checks passed: {sum(checks)}/{len(checks)}")

    if all(checks):
        print("PASS: GitOps infrastructure validated.")
        return 0

    print("FAIL: GitOps infrastructure validation incomplete.")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
