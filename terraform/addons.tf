# =========================== PERMISSIONS FOR IN-CLUSTER CONTROLLERS ===========================
# We use EKS Pod Identity: a Kubernetes service account is mapped to an IAM role,
# so the controller pods get AWS permissions with no access keys and no OIDC setup.

# The agent that hands IAM credentials to pods
resource "aws_eks_addon" "pod_identity_agent" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = "eks-pod-identity-agent"
  depends_on   = [aws_eks_node_group.default]
}

# Trust policy shared by the roles below: "EKS Pod Identity may assume this role"
data "aws_iam_policy_document" "pod_identity_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole", "sts:TagSession"]

    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

# ---------- AWS Load Balancer Controller (creates the ALB from the Ingress) ----------
data "http" "lbc_policy" {
  url = var.lbc_iam_policy_url

  lifecycle {
    postcondition {
      condition     = self.status_code == 200
      error_message = "Could not download the AWS Load Balancer Controller IAM policy from lbc_iam_policy_url."
    }
  }
}

resource "aws_iam_policy" "lbc" {
  name   = "${var.cluster_name}-aws-load-balancer-controller"
  policy = data.http.lbc_policy.response_body
}

resource "aws_iam_role" "lbc" {
  name               = "${var.cluster_name}-aws-load-balancer-controller"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
}

resource "aws_iam_role_policy_attachment" "lbc" {
  role       = aws_iam_role.lbc.name
  policy_arn = aws_iam_policy.lbc.arn
}

resource "aws_eks_pod_identity_association" "lbc" {
  cluster_name    = aws_eks_cluster.this.name
  namespace       = "kube-system"
  service_account = "aws-load-balancer-controller"   # same name as in gitops/applications/aws-load-balancer-controller.yaml
  role_arn        = aws_iam_role.lbc.arn
  depends_on      = [aws_eks_addon.pod_identity_agent]
}

# ---------- ExternalDNS (creates the Route 53 record for the Ingress host) ----------
resource "aws_iam_role" "external_dns" {
  count              = local.dns_enabled ? 1 : 0
  name               = "${var.cluster_name}-external-dns"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
}

resource "aws_iam_role_policy" "external_dns" {
  count = local.dns_enabled ? 1 : 0
  name  = "route53-records"
  role  = aws_iam_role.external_dns[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["route53:ChangeResourceRecordSets"]
        Resource = ["arn:aws:route53:::hostedzone/${data.aws_route53_zone.this[0].zone_id}"]   # only YOUR zone
      },
      {
        Effect   = "Allow"
        Action   = ["route53:ListHostedZones", "route53:ListResourceRecordSets", "route53:ListTagsForResource"]
        Resource = ["*"]
      }
    ]
  })
}

resource "aws_eks_pod_identity_association" "external_dns" {
  count           = local.dns_enabled ? 1 : 0
  cluster_name    = aws_eks_cluster.this.name
  namespace       = "external-dns"
  service_account = "external-dns"                   # same name as in gitops/applications/external-dns.yaml
  role_arn        = aws_iam_role.external_dns[0].arn
  depends_on      = [aws_eks_addon.pod_identity_agent]
}
