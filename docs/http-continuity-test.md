# HTTP Service Continuity Test

## Objective

Evaluate HTTP service availability during the replacement
of an Nginx pod in a replicated Kubernetes deployment.

## Test environment

- Kubernetes: v1.37.0
- Cluster: production-lab
- Worker nodes: 2
- Namespace: production
- Nginx image: nginx:1.28-alpine
- Desired replicas: 3
- HTTP client: BusyBox 1.37
- Request interval: approximately 1 second

## Internal connectivity

The diagnostic pod successfully accessed Nginx through
the internal Kubernetes service DNS name:

    nginx.production.svc.cluster.local

The server returned the default Nginx HTML page.

## Manual test results

| Metric | Observed result |
|---|---|
| HTTP requests | 40 |
| Successful requests | 40 |
| Failed requests | 0 |
| Observed request success rate | 100% |
| Observation period | 39 seconds |
| Replica recovery time | 7 seconds |
| Final ready replicas | 3/3 |
| Deleted pod suffix | csdnx |
| Replacement pod suffix | zjcs2 |

The HTTP requests succeeded throughout the observation
period. In a separate terminal, the recovery script
reported that Kubernetes restored three ready replicas
in seven seconds.

## Limitations

The manual test did not record a shared timestamp for
the pod deletion and HTTP requests. Therefore, the
overlap between both operations cannot be independently
confirmed.

The automated test coordinates both operations to
provide more reliable experimental results.

## Reproducing the automated test

    ./scripts/test-http-continuity.sh

The script sends HTTP requests, triggers pod deletion,
monitors replica recovery and counts successful and
failed requests.
