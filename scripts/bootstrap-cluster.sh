#!/usr/bin/env bash
# One-time cluster bootstrap. Run it ON THE JENKINS SERVER (ssh in as ubuntu):
# that machine already has aws, kubectl and helm, and its IAM role is cluster admin.
#
#   export REPO_URL=https://github.com/<you>/<repo>.git
#   export DOMAIN_NAME=example.com        # optional: only if you set domain_name in Terraform
#   ./scripts/bootstrap-cluster.sh
set -euo pipefail

: "${REPO_URL:?Set REPO_URL first, e.g. export REPO_URL=https://github.com/<you>/<repo>.git}"
CLUSTER_NAME="${CLUSTER_NAME:-devops-eks}"      # must match var.cluster_name
AWS_REGION="${AWS_REGION:-us-east-1}"
DOMAIN_NAME="${DOMAIN_NAME:-}"                  # empty = no ExternalDNS
export AWS_DEFAULT_REGION="$AWS_REGION"
APPS_DIR="$(cd "$(dirname "$0")/../gitops/applications" && pwd)"

echo "==> 1/4 Connecting to cluster $CLUSTER_NAME"
aws eks update-kubeconfig --name "$CLUSTER_NAME" --region "$AWS_REGION"
VPC_ID="$(aws eks describe-cluster --name "$CLUSTER_NAME" \
          --query 'cluster.resourcesVpcConfig.vpcId' --output text)"
echo "    VPC: $VPC_ID"

echo "==> 2/4 Installing Argo CD (the only thing installed by hand; it installs everything else)"
helm repo add argo https://argoproj.github.io/argo-helm >/dev/null 2>&1 || true
helm repo update >/dev/null
helm upgrade --install argocd argo/argo-cd --namespace argocd --create-namespace \
  ${ARGOCD_CHART_VERSION:+--version "$ARGOCD_CHART_VERSION"} --wait --timeout 10m

# Fill the __PLACEHOLDERS__ in the Application files with this environment's values
render() {
  sed -e "s|__REPO_URL__|$REPO_URL|g" \
      -e "s|__CLUSTER_NAME__|$CLUSTER_NAME|g" \
      -e "s|__AWS_REGION__|$AWS_REGION|g" \
      -e "s|__VPC_ID__|$VPC_ID|g" \
      -e "s|__DOMAIN_NAME__|$DOMAIN_NAME|g" "$1"
}

echo "==> 3/4 Telling Argo CD what to deploy"
for app in aws-load-balancer-controller monitoring node-app; do
  render "$APPS_DIR/$app.yaml" | kubectl apply -f -
done
if [ -n "$DOMAIN_NAME" ]; then
  render "$APPS_DIR/external-dns.yaml" | kubectl apply -f -
else
  echo "    (DOMAIN_NAME not set: skipping ExternalDNS, you will use the raw ALB hostname over HTTP)"
fi

echo "==> 4/4 Done. Argo CD is now syncing everything. Useful commands:"
echo "    kubectl -n argocd get applications"
echo "    Argo CD admin password:"
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
echo "    UI (from your laptop):  ssh -L 8080:localhost:8080 ubuntu@<jenkins-ip>   then on Jenkins: kubectl -n argocd port-forward svc/argocd-server 8080:443"
