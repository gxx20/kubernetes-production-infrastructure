#!/usr/bin/env python3

"""Generate Metrics Server network policies from cluster topology."""

import ipaddress
import json
import subprocess
import sys
from pathlib import Path

import yaml

context = sys.argv[1]
root = Path(__file__).resolve().parents[1]


def get_json(*args):
    return json.loads(subprocess.check_output(
        ["kubectl", "--context", context, *args, "-o", "json"],
        text=True,
    ))


def peer(address):
    ip = ipaddress.ip_address(address)
    return {
        "ipBlock": {
            "cidr": f"{ip}/{ip.max_prefixlen}"
        }
    }


def rule(direction, addresses, port):
    return {
        direction: [peer(ip) for ip in sorted(set(addresses))],
        "ports": [{"protocol": "TCP", "port": port}],
    }


nodes = get_json("get", "nodes")["items"]

service = get_json(
    "-n", "default", "get", "service", "kubernetes"
)

slices = get_json(
    "-n", "default", "get", "endpointslices",
    "-l", "kubernetes.io/service-name=kubernetes",
)

policies = list(yaml.safe_load_all(
    (root / "autoscaling/metrics-server/networkpolicy.yaml")
    .read_text()
))

policy = next(
    p for p in policies
    if p["metadata"]["name"] == "metrics-server-network"
)

control_planes = []
kubelets = {}

for node in nodes:
    name = node["metadata"]["name"]
    labels = node["metadata"].get("labels", {})

    addresses = [
        a["address"] for a in node["status"]["addresses"]
        if a["type"] == "InternalIP"
    ]

    if not addresses:
        raise SystemExit(f"ERROR: Missing InternalIP: {name}")

    port = node["status"]["daemonEndpoints"]["kubeletEndpoint"]["Port"]

    kubelets.setdefault(port, []).extend(addresses)

    if "node-role.kubernetes.io/control-plane" in labels:
        control_planes.extend(addresses)

if not control_planes or not kubelets:
    raise SystemExit("ERROR: Incomplete node topology.")

policy["spec"]["ingress"] = [
    rule("from", control_planes, 10250)
]

# Preserve DNS access from the existing policy.
egress = [
    r for r in policy["spec"]["egress"]
    if not any("ipBlock" in p for p in r.get("to", []))
]

service_ip = service["spec"]["clusterIP"]

https_ports = [
    p["port"] for p in service["spec"]["ports"]
    if p.get("name") == "https"
    and p.get("protocol", "TCP") == "TCP"
]

if not https_ports:
    raise SystemExit("ERROR: Kubernetes HTTPS service port missing.")

for port in https_ports:
    egress.append(rule("to", [service_ip], port))

endpoints = {}

for item in slices["items"]:
    for endpoint in item["endpoints"]:
        if endpoint.get("conditions", {}).get("ready") is False:
            continue

        for port in item["ports"]:
            if (
                port.get("name") == "https"
                and port.get("protocol", "TCP") == "TCP"
                and port.get("port")
            ):
                endpoints.setdefault(
                    port["port"], []
                ).extend(endpoint["addresses"])

if not endpoints:
    raise SystemExit("ERROR: No ready Kubernetes API endpoints.")

for port, addresses in sorted(endpoints.items()):
    egress.append(rule("to", addresses, port))

for port, addresses in sorted(kubelets.items()):
    egress.append(rule("to", addresses, port))

policy["spec"]["egress"] = egress

print(yaml.safe_dump_all(
    policies,
    sort_keys=False,
    explicit_start=True,
))
