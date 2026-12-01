#!/usr/bin/env bash
# Run on the Jenkins server BEFORE `terraform destroy`.
# Order matters: the Ingress must be deleted while the load balancer controller and
# ExternalDNS are still running, otherwise the ALB and DNS records are left behind (and cost money).
set -uo pipefail

echo "==> Deleting the app (removes the Ingress -> the ALB, and the DNS record via ExternalDNS)"
kubectl -n argocd delete application node-app --wait=true --timeout=300s || true

echo "==> Giving ExternalDNS and the controller time to clean up (2 min)"
sleep 120

echo "==> Deleting the remaining Argo CD applications"
kubectl -n argocd delete application external-dns monitoring aws-load-balancer-controller \
  --ignore-not-found --wait=true --timeout=300s || true

echo "==> Uninstalling Argo CD"
helm -n argocd uninstall argocd || true

echo "==> Check there is no load balancer left:"
aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName' --output text || true
echo "If the list is empty you can now run: terraform destroy"
