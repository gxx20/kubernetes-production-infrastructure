#!/usr/bin/env bash

set -euo pipefail

CONTEXT="${KUBE_CONTEXT:?ERROR: Set KUBE_CONTEXT explicitly}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

command -v kubectl >/dev/null 2>&1 || {
    echo "ERROR: kubectl is required." >&2
    exit 1
}

command -v python3 >/dev/null 2>&1 || {
    echo "ERROR: Python 3 is required." >&2
    exit 1
}

exec python3 - "$CONTEXT" "$ROOT_DIR" <<'PYTHON'
import copy
import ipaddress
import json
import os
import signal
import subprocess
import sys
import time
import uuid
from pathlib import Path


CONTEXT = sys.argv[1]
ROOT = Path(sys.argv[2])
MANIFEST_DIR = ROOT / "security/network-policy-tests"

RUN_ID = uuid.uuid4().hex[:12]
NS_A = f"netpol-a-{RUN_ID}"
NS_B = f"netpol-b-{RUN_ID}"

NAMESPACE_MAP = {
    "network-policy-validation": NS_A,
    "network-policy-peer": NS_B,
    "production": NS_A,
}

CREATED_NAMESPACES = []
NODE_MAP = {}
PASSED = 0
FAILED = 0
TEST_MODE = os.environ.get("NETPOL_TEST_MODE", "normal")


def log(message):
    print(message, flush=True)


def kubectl(*args, payload=None, check=True, timeout=60):
    command = [
        "kubectl",
        "--context", CONTEXT,
        "--request-timeout=30s",
        *args,
    ]

    result = subprocess.run(
        command,
        input=payload,
        capture_output=True,
        text=True,
        timeout=timeout,
    )

    if check and result.returncode != 0:
        raise RuntimeError(
            f"Command failed: {' '.join(command)}\n"
            f"{result.stderr.strip()}\n"
            f"{result.stdout.strip()}"
        )

    return result


def get_json(*args):
    return json.loads(
        kubectl(*args, "-o", "json").stdout
    )


def apply_object(resource):
    return kubectl(
        "apply", "-f", "-",
        payload=json.dumps(resource),
    )


def record(name, success, details=""):
    global PASSED, FAILED

    if success:
        PASSED += 1
        log(f"PASS: {name}")
    else:
        FAILED += 1
        log(f"FAIL: {name}")

        if details:
            log(details)


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def discover_nodes():
    nodes = get_json("get", "nodes")["items"]
    workers = []

    for node in nodes:
        metadata = node["metadata"]
        labels = metadata.get("labels", {})
        conditions = node["status"].get("conditions", [])

        ready = any(
            item["type"] == "Ready"
            and item["status"] == "True"
            for item in conditions
        )

        control_plane = (
            "node-role.kubernetes.io/control-plane" in labels
            or "node-role.kubernetes.io/master" in labels
        )

        if (
            ready
            and not control_plane
            and not node["spec"].get("unschedulable", False)
        ):
            workers.append(
                labels["kubernetes.io/hostname"]
            )

    workers.sort()

    require(
        len(workers) >= 2,
        "At least two ready worker nodes are required.",
    )

    NODE_MAP.update({
        "production-lab-worker": workers[0],
        "production-lab-worker2": workers[1],
    })

    log(f"Worker A: {workers[0]}")
    log(f"Worker B: {workers[1]}")


def production_snapshot():
    result = kubectl(
        "get", "namespace", "production",
        "--ignore-not-found", "-o", "json",
    )

    if not result.stdout.strip():
        return None

    resources = get_json(
        "-n", "production",
        "get", "pods,pvc,networkpolicies",
    )["items"]

    return sorted(
        (
            item["kind"],
            item["metadata"]["name"],
            item["metadata"]["uid"],
            json.dumps(
                item.get("spec", {}),
                sort_keys=True,
            ),
        )
        for item in resources
    )


def create_namespace(namespace):
    labels = {
        "app.kubernetes.io/managed-by":
            "network-policy-tests",
        "netpol-test-run": RUN_ID,
    }

    for mode in ("enforce", "warn", "audit"):
        labels[f"pod-security.kubernetes.io/{mode}"] = (
            "restricted"
        )
        labels[
            f"pod-security.kubernetes.io/{mode}-version"
        ] = "v1.37"

    resource = {
        "apiVersion": "v1",
        "kind": "Namespace",
        "metadata": {
            "name": namespace,
            "labels": labels,
        },
    }

    kubectl(
        "create", "-f", "-",
        payload=json.dumps(resource),
    )

    CREATED_NAMESPACES.append(namespace)
    log(f"Created namespace: {namespace}")


def render_pod(resource):
    pod = copy.deepcopy(resource)

    metadata = pod["metadata"]
    source_namespace = metadata["namespace"]

    metadata["namespace"] = NAMESPACE_MAP[source_namespace]

    selector = pod["spec"].get("nodeSelector", {})

    if "kubernetes.io/hostname" in selector:
        original = selector["kubernetes.io/hostname"]

        selector["kubernetes.io/hostname"] = (
            NODE_MAP[original]
        )

    require(
        metadata["namespace"] in (NS_A, NS_B),
        "Refusing to deploy outside test namespaces.",
    )

    return pod


def load_pods(filename):
    resource = json.loads(
        (MANIFEST_DIR / filename).read_text(
            encoding="utf-8"
        )
    )

    if resource["kind"] == "List":
        items = resource["items"]
    else:
        items = [resource]

    return [render_pod(item) for item in items]


def render_yaml(filename):
    content = (MANIFEST_DIR / filename).read_text(
        encoding="utf-8"
    )

    for source, target in NAMESPACE_MAP.items():
        content = content.replace(
            f"namespace: {source}\n",
            f"namespace: {target}\n",
        )

        content = content.replace(
            f"kubernetes.io/metadata.name: {source}\n",
            f"kubernetes.io/metadata.name: {target}\n",
        )

    return content


def apply_yaml(filename):
    content = render_yaml(filename)

    validation = kubectl(
        "apply", "--dry-run=server",
        "-f", "-", "-o", "json",
        payload=content,
    )

    resource = json.loads(validation.stdout)

    require(
        resource["metadata"]["namespace"] in (NS_A, NS_B),
        "Refusing to apply resources outside test namespaces.",
    )

    require(
        resource["kind"] in ("Service", "NetworkPolicy"),
        "Unexpected resource kind.",
    )

    return kubectl(
        "apply", "-f", "-",
        payload=content,
    )


def deploy_workloads():
    filenames = (
        "workloads.json",
        "peer-clients.json",
        "port-server.json",
        "decoy-server.json",
    )

    pods = []

    for filename in filenames:
        pods.extend(load_pods(filename))

    for pod in pods:
        apply_object(pod)

        log(
            f"Created {pod['metadata']['namespace']}/"
            f"{pod['metadata']['name']}"
        )

    for namespace in (NS_A, NS_B):
        kubectl(
            "-n", namespace,
            "wait", "--for=condition=Ready",
            "pod", "--all", "--timeout=180s",
            timeout=210,
        )

    apply_yaml("port-server-service.yaml")

    record("Temporary workloads are ready", True)


def pod_ip(namespace, pod):
    resource = get_json(
        "-n", namespace, "get", "pod", pod,
    )

    address = resource["status"].get("podIP", "")
    ipaddress.IPv4Address(address)

    return address


def service_ip(namespace, service):
    resource = get_json(
        "-n", namespace, "get", "service", service,
    )

    address = resource["spec"]["clusterIP"]
    ipaddress.IPv4Address(address)

    return address


def http_check(
    namespace,
    pod,
    destination,
    expected_body,
    allowed=True,
    attempts=5,
):
    url = f"http://{destination}/"
    result = None
    consecutive_matches = 0
    required_matches = 1 if allowed else 2

    for attempt in range(attempts):
        result = kubectl(
            "-n", namespace,
            "exec", pod, "--",
            "wget", "-T", "3", "-S", "-O-",
            url,
            check=False,
            timeout=15,
        )

        output = result.stdout + result.stderr

        if allowed:
            success = (
                result.returncode == 0
                and "HTTP/1.1 200 OK" in output
                and expected_body == result.stdout.strip()
            )
        else:
            success = (
                result.returncode == 1
                and "wget: download timed out" in output
                and "Connecting to " in output
                and "HTTP/1." not in output
            )

        if success:
            consecutive_matches += 1
        else:
            consecutive_matches = 0

        if consecutive_matches >= required_matches:
            break

        if attempt + 1 < attempts:
            time.sleep(2)

    success = consecutive_matches >= required_matches

    expectation = "allowed" if allowed else "blocked"

    record(
        f"{namespace}/{pod} -> {url} ({expectation})",
        success,
        output.strip(),
    )

    if success and not allowed:
        log("Evidence: two consecutive network timeouts.")

    return success


def baseline():
    log("\nT1: Baseline connectivity")

    server = pod_ip(NS_A, "netpol-server")
    port_server = pod_ip(NS_A, "netpol-port-server")
    decoy = pod_ip(NS_B, "netpol-decoy-server")

    service = service_ip(
        NS_A, "netpol-port-service"
    )

    service_dns = (
        f"netpol-port-service.{NS_A}.svc.cluster.local"
    )

    destinations = (
        (f"{server}:8080", "Network policy validation"),
        (
            f"{port_server}:8080",
            "Network policy port validation",
        ),
        (
            f"{port_server}:9090",
            "Network policy port validation",
        ),
        (f"{decoy}:8080", "Network policy validation"),
        (
            f"{service}:80",
            "Network policy port validation",
        ),
        (
            f"{service}:81",
            "Network policy port validation",
        ),
        (
            f"{service_dns}:80",
            "Network policy port validation",
        ),
        (
            f"{service_dns}:81",
            "Network policy port validation",
        ),
    )

    clients = (
        (NS_A, "netpol-client-allowed"),
        (NS_A, "netpol-client-denied"),
        (NS_B, "netpol-peer-allowed"),
        (NS_B, "netpol-peer-denied"),
    )

    failures_before = FAILED

    for namespace, pod in clients:
        for destination, body in destinations:
            http_check(
                namespace, pod, destination, body
            )

    require(
        FAILED == failures_before,
        "Baseline connectivity failed.",
    )



def remove_policy(namespace, name):
    require(
        namespace in (NS_A, NS_B),
        "Refusing to delete policies outside test namespaces.",
    )

    kubectl(
        "-n", namespace,
        "delete", "networkpolicy", name,
        "--wait=true",
    )

    log(f"Removed policy: {namespace}/{name}")


def require_campaign(failures_before, name):
    require(
        FAILED == failures_before,
        f"{name} validation failed.",
    )


def server_check(namespace, pod, allowed=True):
    return http_check(
        namespace,
        pod,
        f"{pod_ip(NS_A, 'netpol-server')}:8080",
        "Network policy validation",
        allowed=allowed,
    )


def ingress_tests():
    clients = (
        (NS_A, "netpol-client-allowed"),
        (NS_A, "netpol-client-denied"),
        (NS_B, "netpol-peer-allowed"),
        (NS_B, "netpol-peer-denied"),
    )

    log("\nT2: Default Deny Ingress")
    failures_before = FAILED

    apply_yaml("default-deny-ingress.yaml")
    time.sleep(5)

    for namespace, pod in clients:
        server_check(namespace, pod, allowed=False)

    require_campaign(
        failures_before,
        "Default Deny Ingress",
    )

    log("\nT3: Selective Ingress")
    failures_before = FAILED

    apply_yaml("allow-selected-ingress.yaml")
    time.sleep(5)

    for namespace, pod in clients:
        allowed = (
            namespace == NS_A
            and pod == "netpol-client-allowed"
        )

        server_check(namespace, pod, allowed=allowed)

    require_campaign(
        failures_before,
        "Selective Ingress",
    )

    log("\nT4: Ingress restoration")
    failures_before = FAILED

    remove_policy(NS_A, "allow-selected-ingress")
    remove_policy(NS_A, "default-deny-ingress")

    time.sleep(5)

    for namespace, pod in clients:
        server_check(namespace, pod)

    require_campaign(
        failures_before,
        "Ingress restoration",
    )


def set_access_label(pod, access):
    kubectl(
        "-n", NS_A,
        "label", "pod", pod,
        f"access={access}",
        "--overwrite",
    )

    log(f"Updated label: {pod} access={access}")


def egress_tests():
    allowed_client = "netpol-client-allowed"
    denied_client = "netpol-client-denied"

    log("\nT5: Default Deny Egress")
    failures_before = FAILED

    apply_yaml("default-deny-egress.yaml")
    time.sleep(5)

    server_check(NS_A, allowed_client, allowed=False)
    server_check(NS_A, denied_client, allowed=False)

    require_campaign(
        failures_before,
        "Default Deny Egress",
    )

    log("\nT6: Selective Egress")
    failures_before = FAILED

    apply_yaml("allow-selected-egress.yaml")
    time.sleep(5)

    server_check(NS_A, allowed_client)
    server_check(NS_A, denied_client, allowed=False)

    require_campaign(
        failures_before,
        "Selective Egress",
    )

    log("\nT7: Dynamic label selection")
    failures_before = FAILED

    set_access_label(allowed_client, "denied")
    set_access_label(denied_client, "allowed")

    time.sleep(5)

    server_check(NS_A, allowed_client, allowed=False)
    server_check(NS_A, denied_client)

    require_campaign(
        failures_before,
        "Dynamic label selection",
    )

    set_access_label(allowed_client, "allowed")
    set_access_label(denied_client, "denied")

    log("\nT8: Egress restoration")
    failures_before = FAILED

    remove_policy(NS_A, "allow-selected-egress")
    remove_policy(NS_A, "default-deny-egress")

    time.sleep(5)

    server_check(NS_A, allowed_client)
    server_check(NS_A, denied_client)

    require_campaign(
        failures_before,
        "Egress restoration",
    )



def local_clients():
    return (
        "netpol-client-allowed",
        "netpol-client-denied",
    )


def port_destinations(include_dns=True):
    pod = pod_ip(NS_A, "netpol-port-server")
    service = service_ip(NS_A, "netpol-port-service")
    dns = f"netpol-port-service.{NS_A}.svc.cluster.local"

    destinations = [
        (f"{pod}:8080", True),
        (f"{pod}:9090", False),
        (f"{service}:80", True),
        (f"{service}:81", False),
    ]

    if include_dns:
        destinations.extend([
            (f"{dns}:80", True),
            (f"{dns}:81", False),
        ])

    return destinations


def port_check(namespace, pod, destination, allowed):
    return http_check(
        namespace,
        pod,
        destination,
        "Network policy port validation",
        allowed=allowed,
    )


def port_filtering_tests():
    log("\nT9: Ingress port filtering")
    failures_before = FAILED

    apply_yaml("restrict-ingress-port.yaml")
    time.sleep(5)

    for client in local_clients():
        for destination, primary in port_destinations():
            allowed = (
                client == "netpol-client-allowed"
                and primary
            )

            port_check(
                NS_A, client, destination, allowed
            )

    require_campaign(
        failures_before,
        "Ingress port filtering",
    )

    remove_policy(NS_A, "restrict-ingress-port")
    time.sleep(5)

    log("\nT10: Egress port filtering")
    failures_before = FAILED

    apply_yaml("restrict-egress-port.yaml")
    time.sleep(5)

    for client in local_clients():
        for destination, primary in port_destinations(
            include_dns=False
        ):
            port_check(
                NS_A, client, destination, primary
            )

        server_check(NS_A, client, allowed=False)

    port_server = pod_ip(NS_A, "netpol-port-server")

    for port in (8080, 9090):
        port_check(
            NS_B,
            "netpol-peer-allowed",
            f"{port_server}:{port}",
            True,
        )

    require_campaign(
        failures_before,
        "Egress port filtering",
    )

    remove_policy(NS_A, "restrict-egress-port")
    time.sleep(5)


def discover_dns_endpoints():
    resources = get_json(
        "-n", "kube-system",
        "get", "pods",
        "-l", "k8s-app=kube-dns",
    )["items"]

    addresses = []

    for resource in resources:
        conditions = resource["status"].get(
            "conditions", []
        )

        ready = any(
            item["type"] == "Ready"
            and item["status"] == "True"
            for item in conditions
        )

        if ready:
            address = resource["status"]["podIP"]
            ipaddress.IPv4Address(address)
            addresses.append(address)

    require(
        len(addresses) == 2,
        "Expected two ready CoreDNS endpoints.",
    )

    return sorted(addresses)


def metrics_check(namespace, pod, address, allowed):
    url = f"http://{address}:9153/metrics"

    consecutive = 0
    required = 1 if allowed else 2
    output = ""

    for attempt in range(5):
        result = kubectl(
            "-n", namespace,
            "exec", pod, "--",
            "wget", "-T", "3", "-S",
            "-O", "/dev/null", url,
            check=False,
            timeout=15,
        )

        output = result.stdout + result.stderr

        if allowed:
            matches = (
                result.returncode == 0
                and "HTTP/1.1 200 OK" in output
            )
        else:
            matches = (
                result.returncode == 1
                and "wget: download timed out" in output
                and "Connecting to " in output
                and "HTTP/1." not in output
            )

        consecutive = consecutive + 1 if matches else 0

        if consecutive >= required:
            break

        if attempt < 4:
            time.sleep(2)

    expectation = "allowed" if allowed else "blocked"

    record(
        f"{namespace}/{pod} -> CoreDNS metrics "
        f"{address} ({expectation})",
        consecutive >= required,
        output.strip(),
    )


def dns_check(pod, allowed):
    hostname = "kubernetes.default.svc.cluster.local."

    expected = service_ip("default", "kubernetes")

    consecutive = 0
    required = 1 if allowed else 2
    output = ""

    for attempt in range(5):
        result = kubectl(
            "-n", NS_A,
            "exec", pod, "--",
            "timeout", "10",
            "nslookup", hostname,
            check=False,
            timeout=20,
        )

        output = result.stdout + result.stderr

        if allowed:
            matches = (
                result.returncode == 0
                and expected in output
                and "kubernetes.default.svc.cluster.local"
                in output
            )
        else:
            matches = (
                result.returncode == 1
                and "connection timed out" in output
                and "no servers could be reached" in output
            )

        consecutive = consecutive + 1 if matches else 0

        if consecutive >= required:
            break

        if attempt < 4:
            time.sleep(2)

    expectation = "allowed" if allowed else "blocked"

    record(
        f"{pod} DNS resolution ({expectation})",
        consecutive >= required,
        output.strip(),
    )


def dns_tcp_check(pod, address):
    result = kubectl(
        "-n", NS_A,
        "exec", pod, "--",
        "timeout", "5",
        "nc", "-z", "-w", "3",
        address, "53",
        check=False,
        timeout=15,
    )

    record(
        f"{pod} -> DNS TCP 53",
        result.returncode == 0,
        result.stdout + result.stderr,
    )


def dns_filtering_tests():
    log("\nT11: DNS filtering")
    failures_before = FAILED

    endpoints = discover_dns_endpoints()
    dns_service = service_ip("kube-system", "kube-dns")

    log("Checking unrestricted DNS and metrics.")

    for client in local_clients():
        dns_check(client, allowed=True)

        for address in endpoints:
            metrics_check(
                NS_A, client, address, True
            )

    require_campaign(
        failures_before,
        "DNS baseline",
    )

    apply_yaml("restrict-egress-port.yaml")
    time.sleep(5)

    log("Checking DNS isolation.")

    for client in local_clients():
        dns_check(client, allowed=False)

    require_campaign(
        failures_before,
        "DNS isolation",
    )

    apply_yaml("allow-dns-egress.yaml")
    time.sleep(5)

    log("Checking explicit DNS authorization.")

    for client in local_clients():
        dns_check(client, allowed=True)
        dns_tcp_check(client, dns_service)

        for address in endpoints:
            metrics_check(
                NS_A, client, address, False
            )

    log("Checking metrics availability from peer.")

    for address in endpoints:
        metrics_check(
            NS_B,
            "netpol-peer-allowed",
            address,
            True,
        )

    service_dns = (
        f"netpol-port-service.{NS_A}.svc.cluster.local"
    )

    for client in local_clients():
        port_check(
            NS_A, client,
            f"{service_dns}:80", True,
        )

        port_check(
            NS_A, client,
            f"{service_dns}:81", False,
        )

    require_campaign(
        failures_before,
        "DNS filtering",
    )

    remove_policy(NS_A, "allow-dns-egress")
    remove_policy(NS_A, "restrict-egress-port")
    time.sleep(5)

    log("Checking unrestricted metrics restoration.")

    for client in local_clients():
        for address in endpoints:
            metrics_check(
                NS_A, client, address, True
            )

    require_campaign(
        failures_before,
        "DNS and metrics restoration",
    )



def peer_clients():
    return (
        "netpol-peer-allowed",
        "netpol-peer-denied",
    )


def decoy_check(namespace, pod, allowed=True):
    return http_check(
        namespace,
        pod,
        f"{pod_ip(NS_B, 'netpol-decoy-server')}:8080",
        "Network policy validation",
        allowed=allowed,
    )


def cross_namespace_tests():
    log("\nT12: Cross-namespace Ingress")
    failures_before = FAILED

    apply_yaml("allow-cross-namespace-ingress.yaml")
    time.sleep(5)

    for client in local_clients():
        server_check(NS_A, client, allowed=False)

    server_check(NS_B, "netpol-peer-allowed")
    server_check(
        NS_B, "netpol-peer-denied", allowed=False
    )

    require_campaign(
        failures_before,
        "Cross-namespace Ingress",
    )

    remove_policy(
        NS_A, "allow-cross-namespace-ingress"
    )

    log("\nT13: Cross-namespace Egress")
    failures_before = FAILED

    apply_yaml("allow-cross-namespace-egress.yaml")
    time.sleep(5)

    port_server = pod_ip(
        NS_A, "netpol-port-server"
    )

    for client in peer_clients():
        server_check(NS_B, client)

        decoy_check(
            NS_B, client, allowed=False
        )

        port_check(
            NS_B, client,
            f"{port_server}:8080", False,
        )

    require_campaign(
        failures_before,
        "Cross-namespace Egress",
    )

    log("\nT14: Combined policies")
    failures_before = FAILED

    apply_yaml("allow-cross-namespace-ingress.yaml")
    time.sleep(5)

    for client in peer_clients():
        server_check(
            NS_B,
            client,
            allowed=(client == "netpol-peer-allowed"),
        )

        decoy_check(
            NS_B, client, allowed=False
        )

    require_campaign(
        failures_before,
        "Combined policies",
    )

    log("\nT15: Cross-namespace restoration")
    failures_before = FAILED

    remove_policy(
        NS_B, "allow-cross-namespace-egress"
    )

    remove_policy(
        NS_A, "allow-cross-namespace-ingress"
    )

    time.sleep(5)

    for client in peer_clients():
        server_check(NS_B, client)
        decoy_check(NS_B, client)

        port_check(
            NS_B, client,
            f"{port_server}:8080", True,
        )

    require_campaign(
        failures_before,
        "Cross-namespace restoration",
    )


def combined_service_tests():
    log("\nT16: Combined Service filtering")
    failures_before = FAILED

    apply_yaml("restrict-ingress-port.yaml")
    apply_yaml("restrict-egress-port.yaml")
    apply_yaml("allow-dns-egress.yaml")

    time.sleep(5)

    for client in local_clients():
        for destination, primary in port_destinations():
            allowed = (
                client == "netpol-client-allowed"
                and primary
            )

            port_check(
                NS_A, client,
                destination, allowed,
            )

    require_campaign(
        failures_before,
        "Combined Service filtering",
    )

    remove_policy(NS_A, "allow-dns-egress")
    remove_policy(NS_A, "restrict-egress-port")
    remove_policy(NS_A, "restrict-ingress-port")

    time.sleep(5)


def future_workload_tests():
    log("\nT17: Future workload isolation")
    failures_before = FAILED

    apply_yaml("default-deny-ingress.yaml")
    apply_yaml("default-deny-egress.yaml")

    time.sleep(5)

    pods = load_pods("default-deny-probe.json")

    require(
        len(pods) == 1,
        "Expected exactly one probe pod.",
    )

    probe = pods[0]
    probe_name = probe["metadata"]["name"]

    require(
        probe["metadata"]["namespace"] == NS_A,
        "Unexpected probe namespace.",
    )

    apply_object(probe)

    kubectl(
        "-n", NS_A,
        "wait", "--for=condition=Ready",
        f"pod/{probe_name}",
        "--timeout=180s",
        timeout=210,
    )

    probe_address = pod_ip(NS_A, probe_name)

    http_check(
        NS_A, probe_name,
        "127.0.0.1:8080",
        "Network policy validation",
    )

    for client in peer_clients():
        http_check(
            NS_B, client,
            f"{probe_address}:8080",
            "Network policy validation",
            allowed=False,
        )

    decoy_check(
        NS_A, probe_name, allowed=False
    )

    decoy_check(
        NS_B, "netpol-peer-allowed"
    )

    remove_policy(NS_A, "default-deny-egress")
    remove_policy(NS_A, "default-deny-ingress")

    time.sleep(5)

    for client in peer_clients():
        http_check(
            NS_B, client,
            f"{probe_address}:8080",
            "Network policy validation",
        )

    decoy_check(NS_A, probe_name)

    require_campaign(
        failures_before,
        "Future workload isolation",
    )



def validate_test_mode():
    require(
        TEST_MODE in ("normal", "failure", "interrupt"),
        f"Unsupported test mode: {TEST_MODE}",
    )


def run_fault_injection():
    if TEST_MODE == "failure":
        log("\nInjecting a controlled HTTP validation failure.")

        address = pod_ip(NS_A, "netpol-server")

        success = http_check(
            NS_A,
            "netpol-client-allowed",
            f"{address}:8080",
            "Intentionally incorrect response body",
            attempts=1,
        )

        require(
            success,
            "Controlled HTTP validation failure.",
        )

    elif TEST_MODE == "interrupt":
        log("\nInjecting a controlled SIGTERM interruption.")

        signal.raise_signal(signal.SIGTERM)


def cleanup():
    success = True

    for namespace in reversed(CREATED_NAMESPACES):
        try:
            resource = get_json(
                "get", "namespace", namespace
            )

            labels = resource["metadata"].get(
                "labels", {}
            )

            require(
                labels.get("netpol-test-run") == RUN_ID,
                f"Namespace ownership mismatch: {namespace}",
            )

            kubectl(
                "delete", "namespace", namespace,
                "--wait=true", "--timeout=180s",
                timeout=210,
            )

            verification = kubectl(
                "get", "namespace", namespace,
                "--ignore-not-found", "-o", "name",
            )

            require(
                not verification.stdout.strip(),
                f"Namespace still exists: {namespace}",
            )

            log(f"Deleted namespace: {namespace}")

        except Exception as error:
            success = False
            log(f"ERROR: Cleanup failed: {error}")

    return success


def interrupt_handler(signum, frame):
    raise KeyboardInterrupt(
        f"Received signal {signum}"
    )


def main():
    before = None
    snapshot_taken = False
    completed = False

    log("Starting network policy validation.")
    log(f"Context: {CONTEXT}")
    log(f"Run ID: {RUN_ID}")

    try:
        log("\nChecking prerequisites.")

        validate_test_mode()
        log(f"Test mode: {TEST_MODE}")

        discover_nodes()

        before = production_snapshot()
        snapshot_taken = True

        create_namespace(NS_A)
        create_namespace(NS_B)

        deploy_workloads()
        run_fault_injection()
        baseline()
        ingress_tests()
        egress_tests()
        port_filtering_tests()
        dns_filtering_tests()
        cross_namespace_tests()
        combined_service_tests()
        future_workload_tests()

        completed = True

    except (Exception, KeyboardInterrupt) as error:
        record("Campaign execution", False, str(error))

    finally:
        log("\nCleaning temporary resources.")

        cleanup_ok = cleanup()

        record(
            "Temporary namespace cleanup",
            cleanup_ok,
        )

        if snapshot_taken:
            try:
                unchanged = (
                    production_snapshot() == before
                )

                record(
                    "Production resources unchanged",
                    unchanged,
                )

            except Exception as error:
                record(
                    "Production integrity verification",
                    False,
                    str(error),
                )

        log("\nNetwork policy test summary:")
        log(f"Successful checks: {PASSED}")
        log(f"Failed checks: {FAILED}")
        log(f"Total checks: {PASSED + FAILED}")

    return 0 if completed and FAILED == 0 else 1


signal.signal(signal.SIGTERM, interrupt_handler)

sys.exit(main())
PYTHON
