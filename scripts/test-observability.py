#!/usr/bin/env python3

import json
import subprocess
import time
from collections import Counter

CONTEXT = "kind-production-lab"
NAMESPACE = "monitoring"

BASE = f"/api/v1/namespaces/{NAMESPACE}/services"

PROMETHEUS = (
    BASE
    + "/monitoring-kube-prometheus-prometheus:9090/proxy"
)

ALERTMANAGER = (
    BASE
    + "/monitoring-kube-prometheus-alertmanager:9093/proxy"
)

EXPECTED_ALERTS = {
    "ApplicationUnavailable",
    "ApplicationProbeMissing",
    "NginxInstanceDown",
    "HighHTTPErrorRate",
    "HighHTTPProbeLatency"
}


def fetch(path):
    return subprocess.check_output([
        "kubectl",
        "--context", CONTEXT,
        "--request-timeout=20s",
        "get", "--raw", path
    ], text=True).strip()


def fetch_json(path):
    return json.loads(fetch(path))


def validate():
    checks = []

    def check(name, condition):
        checks.append(bool(condition))
        print(f"{'PASS' if condition else 'FAIL'}: {name}")

    check(
        "Prometheus readiness",
        "Ready" in fetch(PROMETHEUS + "/-/ready")
    )

    check(
        "Alertmanager readiness",
        fetch(ALERTMANAGER + "/-/ready") == "OK"
    )

    targets = fetch_json(
        PROMETHEUS + "/api/v1/targets?state=active"
    )["data"]["activeTargets"]

    health = Counter(t["health"] for t in targets)

    print("Target health:", dict(health))

    production_nginx = fetch_json(
        "/apis/apps/v1/namespaces/production/deployments/nginx"
    )

    helm_nginx = fetch_json(
        "/apis/apps/v1/namespaces/helm-validation/deployments"
    )

    helm_replicas = sum(
        item["spec"].get("replicas", 1)
        for item in helm_nginx["items"]
        if item["metadata"].get("labels", {}).get(
            "app.kubernetes.io/instance"
        ) == "nginx-lab"
    )

    production_replicas = production_nginx["spec"].get(
        "replicas", 1
    )

    argocd_jobs = {
        "monitoring/argocd-application-controller",
        "monitoring/argocd-server",
        "monitoring/argocd-repo-server",
    }

    argocd_targets = [
        target for target in targets
        if target["labels"].get("job") in argocd_jobs
    ]

    expected_targets = (
        27 + production_replicas + helm_replicas + 3
    )

    print("Production Nginx replicas:", production_replicas)
    print("Helm Nginx replicas:", helm_replicas)
    print("Expected targets:", expected_targets)
    print("Discovered targets:", len(targets))

    check(
        "Expected target count",
        len(targets) == expected_targets
        and helm_replicas > 0
    )

    check(
        "All targets UP",
        health["up"] == expected_targets
        and len(argocd_targets) == 3
        and {
            target["labels"]["job"]
            for target in argocd_targets
        } == argocd_jobs
        and all(
            target["health"] == "up"
            for target in argocd_targets
        )
    )

    groups = fetch_json(
        PROMETHEUS + "/api/v1/rules"
    )["data"]["groups"]

    rules = [
        rule
        for group in groups
        for rule in group["rules"]
    ]

    check("Expected rule groups", len(groups) == 32)
    check("Expected rule count", len(rules) == 225)

    check(
        "All rules healthy",
        all(r["health"] == "ok" for r in rules)
    )

    custom = [
        r for r in rules
        if r.get("labels", {}).get("notification")
        == "irs-webhook"
    ]

    check(
        "Five custom alert rules",
        len(custom) == 5
        and {r["name"] for r in custom} == EXPECTED_ALERTS
    )

    check(
        "Custom alerts inactive",
        all(r["state"] == "inactive" for r in custom)
    )

    receivers = fetch_json(
        ALERTMANAGER + "/api/v2/receivers"
    )

    check(
        "Alertmanager receivers",
        {r["name"] for r in receivers}
        == {"null", "irs-webhook"}
    )

    probes = fetch_json(
        PROMETHEUS
        + "/api/v1/query?query=probe_success"
    )["data"]["result"]

    production_probes = [
        p for p in probes
        if p["metric"].get("environment") == "production"
        and p["metric"].get("application") == "nginx"
    ]

    check(
        "Both production probes present",
        len(production_probes) == 2
        and {
            p["metric"].get("probe_type")
            for p in production_probes
        } == {"gateway", "service"}
    )

    check(
        "Both production probes successful",
        len(production_probes) == 2
        and all(
            float(p["value"][1]) == 1
            for p in production_probes
        )
    )

    deployment = fetch_json(
        f"/apis/apps/v1/namespaces/{NAMESPACE}"
        "/deployments/alert-webhook"
    )

    check(
        "Webhook deployment available",
        deployment["status"].get("availableReplicas", 0) == 1
    )

    alerts = fetch_json(
        ALERTMANAGER + "/api/v2/alerts"
    )

    check(
        "No active custom notifications",
        not any(
            a["labels"].get("notification") == "irs-webhook"
            for a in alerts
        )
    )

    print("\n=== Active infrastructure alerts ===")

    for alert in alerts:
        print(
            alert["labels"].get("alertname"),
            alert["labels"].get("severity"),
            alert["labels"].get("instance", "")
        )

    print(
        f"\nChecks passed: {sum(checks)}/{len(checks)}"
    )

    return all(checks)


def main():
    for attempt in range(1, 13):
        print(f"\n=== Validation attempt {attempt}/12 ===")

        try:
            if validate():
                print("\nPASS: Observability validation completed.")
                return 0
        except (
            subprocess.SubprocessError,
            ValueError,
            KeyError
        ) as error:
            print("Validation error:", error)

        if attempt < 12:
            time.sleep(10)

    print("FAIL: Observability validation incomplete.")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
