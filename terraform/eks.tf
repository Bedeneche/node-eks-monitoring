# =========================== EKS CLUSTER ===========================

# Role used by the EKS control plane
resource "aws_iam_role" "eks_cluster_role" {
  name = "eks-cluster-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "eks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "eks_cluster_policy" {
  role       = aws_iam_role.eks_cluster_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

resource "aws_iam_role_policy_attachment" "eks_vpc_resource_controller" {
  role       = aws_iam_role.eks_cluster_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSVPCResourceController"  # FIX: was AmazonEKSServicePolicy
}

# Role used by the worker nodes (EC2 instances)
resource "aws_iam_role" "eks_node_role" {
  name = "eks-node-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "node_worker_policy" {
  role       = aws_iam_role.eks_node_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"          # join the cluster
}

resource "aws_iam_role_policy_attachment" "node_ecr_read" {
  role       = aws_iam_role.eks_node_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly" # pull images from ECR
}

resource "aws_iam_role_policy_attachment" "node_cni_policy" {
  role       = aws_iam_role.eks_node_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"               # pod networking
}

# The control plane
# (FIX: removed eks_cluster_sg / eks_node_sg. EKS creates and manages its own cluster
#  security group, and the old node SG was never attached to anything.)
resource "aws_eks_cluster" "this" {
  name     = var.cluster_name
  role_arn = aws_iam_role.eks_cluster_role.arn
  version  = var.kubernetes_version       # null = EKS default

  # Modern access control: "Access Entries" (API) while still supporting the old aws-auth ConfigMap
  access_config {
    authentication_mode                         = "API_AND_CONFIG_MAP"
    bootstrap_cluster_creator_admin_permissions = true   # whoever runs terraform apply becomes admin
  }

  vpc_config {
    subnet_ids              = local.subnet_ids   # default subnets (cost saving: no NAT/custom VPC)
    endpoint_public_access  = true        # kubectl/Jenkins reach the API over the internet...
    endpoint_private_access = true        # ...nodes talk to it privately inside the VPC
    public_access_cidrs     = [var.allowed_cidr]   # public API reachable only from your IP (Jenkins uses the private endpoint)
  }

  depends_on = [
    aws_iam_role_policy_attachment.eks_cluster_policy,
    aws_iam_role_policy_attachment.eks_vpc_resource_controller,
  ]
}

# Worker nodes
resource "aws_eks_node_group" "default" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "ng1"
  node_role_arn   = aws_iam_role.eks_node_role.arn
  subnet_ids      = local.subnet_ids                # default (public) subnets: nodes get public IPs,
                                                    # so they reach ECR/internet WITHOUT a NAT gateway
  capacity_type   = var.node_capacity_type          # ON_DEMAND (stable) or SPOT (~60-70% cheaper)

  scaling_config {
    desired_size = 2
    min_size     = 1
    max_size     = 3
  }

  update_config {
    max_unavailable = 1                   # upgrade one node at a time
  }

  ami_type       = "AL2023_x86_64_STANDARD"
  instance_types = [var.node_instance_type]

  tags = { Name = "node-eks-worker" }

  depends_on = [
    aws_ec2_tag.cluster_shared,
    aws_iam_role_policy_attachment.node_worker_policy,
    aws_iam_role_policy_attachment.node_ecr_read,
    aws_iam_role_policy_attachment.node_cni_policy,
  ]
}

# FIX: metrics-server is required by the HPA (EKS does not install it by default)
resource "aws_eks_addon" "metrics_server" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = "metrics-server"
  depends_on   = [aws_eks_node_group.default]   # needs nodes to schedule on
}

# FIX: give the Jenkins role permission to deploy to the cluster
resource "aws_eks_access_entry" "jenkins" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = aws_iam_role.jenkins.arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "jenkins_admin" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = aws_iam_role.jenkins.arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"                      # admin on the whole cluster (fine for a lab)
  }

  depends_on = [aws_eks_access_entry.jenkins]
}
