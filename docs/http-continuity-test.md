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

    KUBE_CONTEXT=kind-production-lab ./scripts/test-http-continuity.sh

The script sends HTTP requests, triggers pod deletion,
monitors replica recovery and counts successful and
failed requests.

## Automated test results

The automated test was performed on December 13, 2026.
HTTP requests started before the pod deletion and continued
after the deployment recovered.

| Metric | Observed result |
|---|---|
| Total HTTP requests | 40 |
| Successful requests | 40 |
| Failed requests | 0 |
| Request success rate | 100% |
| Observation period | 40 seconds |
| Desired replicas | 3 |
| Minimum observed ready replicas | 2 |
| Final ready replicas | 3 |
| Replica recovery time | 7 seconds |
| Deleted pod suffix | 7l87j |
| Replacement pod suffix | wtv6p |
| Previous pod IP | 10.244.2.7 |
| Replacement pod IP | 10.244.2.8 |

### Test timeline

All timestamps are recorded in UTC.

| Time | Event |
|---|---|
| 10:31:00 | First HTTP request |
| 10:31:05 | Pod recovery test started |
| 10:31:12 | Three ready replicas restored |
| 10:31:40 | Last HTTP request |

All HTTP requests succeeded during the observation period,
including those performed while the replacement pod
was becoming ready.

The Kubernetes Service remained reachable despite the
change in the backend pod IP address.

### Recovery time comparison

| Test | Recovery time |
|---|---|
| First automated recovery test | 6 seconds |
| Second automated recovery test | 7 seconds |
| Automated HTTP continuity test | 7 seconds |
| Mean recovery time | 6.67 seconds |

### Experimental limitations

The results describe a single HTTP continuity test and
three replica recovery measurements.

Requests were performed at approximately one-second
intervals. Short interruptions between requests may
not have been detected.

All Kubernetes nodes run on the same physical host.
The test therefore evaluates pod-level resilience,
not resilience to physical host failure.
