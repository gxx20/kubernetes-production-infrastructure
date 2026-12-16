#!/usr/bin/env python3

"""Generate network policies for the Argo CD control plane."""

import ipaddress
import json
import subprocess
import sys

import yaml

context = sys.argv[1]
namespace = "argocd"

policies = []


def get_json(*args):
    return json.loads(subprocess.check_output(
        ["kubectl", "--context", context, *args, "-o", "json"],
        text=True,
    ))


def selector(component):
    return {
        "matchLabels": {
            "app.kubernetes.io/name": f"argocd-{component}",
            "app.kubernetes.io/instance": "argocd",
        }
    }


def peer(component):
    return {"podSelector": selector(component)}


def tcp(port):
    return [{"protocol": "TCP", "port": port}]


def ip_peer(address):
    ip = ipaddress.ip_address(address)
    return {
        "ipBlock": {
            "cidr": f"{ip}/{ip.max_prefixlen}"
        }
    }


def policy(name, pod_selector, ingress, egress):
    policies.append({
        "apiVersion": "networking.k8s.io/v1",
        "kind": "NetworkPolicy",
        "metadata": {
            "name": name,
            "namespace": namespace,
        },
        "spec": {
            "podSelector": pod_selector,
            "policyTypes": ["Ingress", "Egress"],
            "ingress": ingress,
            "egress": egress,
        },
    })


def outgoing(component, port):
    return {
        "to": [peer(component)],
        "ports": tcp(port),
    }


def incoming(components, port):
    return {
        "from": [peer(c) for c in components],
        "ports": tcp(port),
    }


dns = {
    "to": [{
        "namespaceSelector": {
            "matchLabels": {
                "kubernetes.io/metadata.name": "kube-system"
            }
        },
        "podSelector": {
            "matchLabels": {"k8s-app": "kube-dns"}
        },
    }],
    "ports": [
        {"protocol": "TCP", "port": 53},
        {"protocol": "UDP", "port": 53},
    ],
}

service = get_json(
    "-n", "default", "get", "service", "kubernetes"
)

slices = get_json(
    "-n", "default", "get", "endpointslices",
    "-l", "kubernetes.io/service-name=kubernetes",
)

api_rules = []
endpoints = set()

for port in service["spec"]["ports"]:
    if port.get("name") == "https":
        api_rules.append({
            "to": [
                ip_peer(service["spec"]["clusterIP"])
            ],
            "ports": tcp(port["port"]),
        })

if not api_rules:
    raise SystemExit("ERROR: Kubernetes HTTPS service missing.")

for item in slices["items"]:
    for endpoint in item["endpoints"]:
        if endpoint.get("conditions", {}).get("ready") is False:
            continue

        for port in item["ports"]:
            if port.get("name") == "https" and port.get("port"):
                for address in endpoint["addresses"]:
                    endpoints.add((address, port["port"]))

if not endpoints:
    raise SystemExit("ERROR: No ready Kubernetes API endpoints.")

for address, port in sorted(endpoints):
    api_rules.append({
        "to": [ip_peer(address)],
        "ports": tcp(port),
    })


policy("default-deny-all", {}, [], [])

policy(
    "application-controller-network",
    selector("application-controller"),
    [],
    [
        dns,
        *api_rules,
        outgoing("repo-server", 8081),
        outgoing("redis", 6379),
    ],
)

policy(
    "server-network",
    selector("server"),
    [],
    [
        dns,
        *api_rules,
        outgoing("repo-server", 8081),
        outgoing("redis", 6379),
    ],
)

policy(
    "repo-server-network",
    selector("repo-server"),
    [
        incoming(
            ["application-controller", "server"],
            8081,
        )
    ],
    [
        dns,
        outgoing("redis", 6379),
    ],
)

policy(
    "redis-network",
    selector("redis"),
    [
        incoming(
            ["application-controller", "server", "repo-server"],
            6379,
        )
    ],
    [],
)

policy(
    "redis-secret-init-network",
    selector("redis-secret-init"),
    [],
    [dns, *api_rules],
)

print(yaml.safe_dump_all(
    policies,
    sort_keys=False,
    explicit_start=True,
))
