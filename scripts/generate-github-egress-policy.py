#!/usr/bin/env python3

"""Generate restricted SSH egress rules from GitHub metadata."""

import ipaddress
import json
import subprocess

import yaml


metadata = json.loads(subprocess.check_output(
    ["gh", "api", "meta"],
    text=True,
))

networks = set()

for cidr in metadata["git"]:
    network = ipaddress.ip_network(cidr)

    if network.version != 4:
        continue

    if not network.is_global:
        raise SystemExit(f"Unexpected network: {network}")

    networks.add(network)

if not networks:
    raise SystemExit("ERROR: No GitHub IPv4 networks found.")

policy = {
    "apiVersion": "networking.k8s.io/v1",
    "kind": "NetworkPolicy",
    "metadata": {
        "name": "repo-server-github-egress",
        "namespace": "argocd",
    },
    "spec": {
        "podSelector": {
            "matchLabels": {
                "app.kubernetes.io/name": "argocd-repo-server",
                "app.kubernetes.io/instance": "argocd",
            },
        },
        "policyTypes": ["Egress"],
        "egress": [{
            "to": [
                {"ipBlock": {"cidr": str(network)}}
                for network in sorted(networks)
            ],
            "ports": [{
                "protocol": "TCP",
                "port": 22,
            }],
        }],
    },
}

print(yaml.safe_dump(policy, sort_keys=False), end='')
