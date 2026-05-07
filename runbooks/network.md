# Runbook: Network

## Symptoms

- Pods can't reach each other or external services
- DNS lookups fail or return wrong IPs
- Service traffic not reaching pods
- Intermittent connection resets
- High latency between pods in different AZs
- Ingress returning 502 / 503

## First Questions

> "Which services? Pod-to-pod or pod-to-external? Cross-namespace or same?"

- Can pods reach the Kubernetes API? (`kubectl exec <pod> -- curl https://kubernetes.default`)
- Is DNS the issue or TCP connectivity?
- Did any CNI or kube-proxy changes happen recently?

---

## Diagnostic Commands

### 1. DNS resolution test

```bash
# Run a one-off debug pod
kubectl run dns-test --image=busybox:1.28 --restart=Never --rm -it \
  -- nslookup kubernetes.default.svc.cluster.local

# Test a specific service
kubectl run dns-test --image=busybox:1.28 --restart=Never --rm -it \
  -- nslookup <service-name>.<namespace>.svc.cluster.local

# Expected: "Address: <ClusterIP>"
# If NXDOMAIN: DNS chain broken — check CoreDNS

# Clean up if needed
kubectl delete pod dns-test --ignore-not-found
```

### 2. CoreDNS health

```bash
kubectl get pods -n kube-system -l k8s-app=kube-dns
kubectl logs -n kube-system -l k8s-app=kube-dns --tail=50 | grep -i "error\|plugin\|panic"

# CoreDNS ConfigMap (check for custom rewrites or broken upstreams)
kubectl get cm -n kube-system coredns -o yaml
```

### 3. CNI plugin health

```bash
# Check DaemonSets — all nodes should have a running CNI pod
kubectl get ds -n kube-system

# Calico
kubectl get pods -n kube-system -l k8s-app=calico-node
kubectl get pods -n kube-system -l app=calico-kube-controllers

# Cilium
kubectl get pods -n kube-system -l k8s-app=cilium
cilium status  # if cilium CLI installed

# Flannel
kubectl get pods -n kube-system -l app=flannel

# AWS VPC CNI
kubectl get pods -n kube-system -l k8s-app=aws-node
```

### 4. kube-proxy

```bash
kubectl get pods -n kube-system -l k8s-app=kube-proxy
kubectl logs -n kube-system -l k8s-app=kube-proxy --tail=30 | grep -i error

# If using eBPF (Cilium without kube-proxy), kube-proxy may be absent — that's OK
```

### 5. Services with no endpoints (black holes)

```bash
kubectl get endpoints -A | awk '$3 == "<none>" {print $1 "/" $2}'

# Investigate a broken service:
kubectl describe endpoints -n <namespace> <service>
kubectl describe service -n <namespace> <service>
# Check: spec.selector matches pod labels?

kubectl get pods -n <namespace> --show-labels | grep <expected-label>
# If labels don't match selector → service can't find pods
```

### 6. Pod-to-pod connectivity test

```bash
# Get the IP of a target pod
kubectl get pod <target-pod> -n <namespace> -o jsonpath='{.status.podIP}'

# Exec into a source pod and ping/curl
kubectl exec -n <namespace> <source-pod> -- curl -s http://<target-pod-ip>:<port>
kubectl exec -n <namespace> <source-pod> -- ping -c3 <target-pod-ip>
```

### 7. Cross-namespace service access

```bash
# Service in another namespace: <service>.<namespace>.svc.cluster.local
kubectl exec -n <namespace> <pod> -- \
  curl http://<service>.<target-namespace>.svc.cluster.local:<port>
```

### 8. Network policies blocking traffic

```bash
kubectl get networkpolicies -A
kubectl describe networkpolicy -n <namespace> <policy-name>
# Check ingress/egress rules — overly restrictive policies drop traffic silently
```

### 9. Ingress issues

```bash
# Check ingress controller pods
kubectl get pods -n ingress-nginx
kubectl logs -n ingress-nginx -l app.kubernetes.io/name=ingress-nginx --tail=50 \
  | grep -i "error\|upstream\|502\|503"

# Check ingress resource
kubectl describe ingress -n <namespace> <ingress-name>
# Verify: backend service name, port, and that the service has endpoints

# Check ingress controller service (is it exposed?)
kubectl get svc -n ingress-nginx
```

---

## Decision Tree

```
Network issue?
│
├─ DNS fails ────────────────────────► nslookup kubernetes in a pod
│   ├─ NXDOMAIN ─────────────────────► CoreDNS pod down or ConfigMap broken
│   ├─ Timeout ──────────────────────► CoreDNS pods unreachable — check CNI
│   └─ Wrong IP ─────────────────────► Stale cache or bad ConfigMap rewrite
│
├─ Service unreachable ──────────────► kubectl get endpoints → if <none>:
│   │                                   - selector label mismatch
│   │                                   - pods not Ready (probe failing)
│   └─ endpoints exist but no traffic:
│       - kube-proxy rules broken: iptables -L -t nat | grep <ClusterIP>
│       - NetworkPolicy blocking traffic
│
├─ Pod-to-pod fails ─────────────────► CNI pod not running on that node?
│                                       kubectl get pods -n kube-system -l k8s-app=<cni>
│                                       Check node-level CNI agent logs
│
├─ External traffic fails ───────────► Ingress controller issue
│                                       Check controller logs for upstream errors
│                                       Verify service endpoints exist
│
└─ Intermittent drops ───────────────► Cross-AZ traffic costs + higher latency
                                        kube-proxy IPVS vs iptables mode
                                        conntrack table full: sysctl net.netfilter.nf_conntrack_count
```

---

## Fix Patterns

| Root Cause | Signal | Fix |
|---|---|---|
| CoreDNS down | DNS timeout or NXDOMAIN for valid names | Restart CoreDNS pods, check resource limits |
| CNI agent not on a node | Pod-to-pod fails on specific node | DaemonSet not scheduled → check node taints |
| Service selector mismatch | Endpoints = `<none>` | Match `spec.selector` in Service to pod labels |
| NetworkPolicy too strict | Intermittent drops, no logs | Audit NetworkPolicy rules, add explicit Allow |
| kube-proxy rules stale | Service IP unreachable but pod IP works | Restart kube-proxy pods |
| Ingress backend 502 | Ingress controller upstream error logs | Fix service name/port in Ingress spec |
| conntrack table full | Drops under high connection rate | Increase `nf_conntrack_max` sysctl |
| Cross-AZ latency | High p99 between regions | Use topology-aware routing, keep replicas local |
