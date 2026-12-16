#!/usr/bin/env python3

"""Validate live Kubelet serving certificates in the KIND cluster."""

import ipaddress
import json
import subprocess
import sys

context = sys.argv[1]

nodes = json.loads(subprocess.check_output(
    ["kubectl", "--context", context, "get", "nodes", "-o", "json"],
    text=True,
))["items"]

control_planes = [
    node["metadata"]["name"]
    for node in nodes
    if "node-role.kubernetes.io/control-plane"
    in node["metadata"].get("labels", {})
]

if not control_planes:
    raise SystemExit("ERROR: No control-plane node found.")

control_plane = control_planes[0]
passed = 0

for node in nodes:
    name = node["metadata"]["name"]

    addresses = [
        a["address"]
        for a in node["status"]["addresses"]
        if a["type"] == "InternalIP"
    ]

    if not addresses:
        raise SystemExit(f"ERROR: Missing InternalIP: {name}")

    address = addresses[0]
    ip = ipaddress.ip_address(address)

    port = node["status"]["daemonEndpoints"]["kubeletEndpoint"]["Port"]

    endpoint = (
        f"[{address}]:{port}"
        if ip.version == 6 else f"{address}:{port}"
    )

    result = subprocess.run(
        [
            "docker", "exec", "-i", control_plane,
            "openssl", "s_client",
            "-connect", endpoint,
            "-CAfile", "/etc/kubernetes/pki/ca.crt",
            "-verify_ip", address,
            "-verify_return_error",
            "-brief",
        ],
        input="",
        text=True,
        capture_output=True,
        timeout=15,
    )

    output = result.stdout + result.stderr

    if result.returncode != 0 or "Verification: OK" not in output:
        print(output)
        raise SystemExit(f"FAIL: Kubelet TLS validation: {name}")

    passed += 1
    print(f"PASS: {name} ({endpoint}) - TLS verified")

print(f"\nKubelet TLS checks passed: {passed}/{len(nodes)}")
