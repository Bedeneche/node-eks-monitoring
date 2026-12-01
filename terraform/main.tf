# =========================== NETWORKING (DEFAULT VPC) ===========================
# COST SAVING: no custom VPC, NAT gateway, internet gateway or route tables are created.
# The default VPC already has an internet gateway and a route table (0.0.0.0/0 -> IGW),
# and its default subnets are public. This removes the NAT gateway (~$32/month + data).

# The account's existing default VPC (if it was deleted, recreate it: aws ec2 create-default-vpc)
data "aws_vpc" "default" {
  default = true
}

# The default subnets of that VPC, only in the AZs we list.
# (Some AZs, e.g. us-east-1e, do not support the EKS control plane, so we choose AZs explicitly.)
data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }

  filter {
    name   = "default-for-az"
    values = ["true"]                       # only the default subnet of each AZ
  }

  filter {
    name   = "availability-zone"
    values = var.availability_zones
  }
}

locals {
  subnet_ids = sort(data.aws_subnets.default.ids)   # stable order; used by Jenkins and EKS
}

# Tag the default subnets so EKS knows where to place internet-facing load balancers.
# (aws_ec2_tag adds a tag to an existing resource without taking ownership of it;
#  the tags are removed again on terraform destroy.)
resource "aws_ec2_tag" "elb_role" {
  for_each    = toset(local.subnet_ids)
  resource_id = each.value
  key         = "kubernetes.io/role/elb"
  value       = "1"
}

resource "aws_ec2_tag" "cluster_shared" {
  for_each    = toset(local.subnet_ids)
  resource_id = each.value
  key         = "kubernetes.io/cluster/${var.cluster_name}"
  value       = "shared"
}

# =========================== CONTAINER REGISTRY ===========================

resource "aws_ecr_repository" "app" {
  name                 = var.ecr_repo_name
  image_tag_mutability = "IMMUTABLE"      # a pushed tag can never be overwritten (traceable releases)
  force_delete         = true             # lab setting: allows `terraform destroy` even if images exist

  image_scanning_configuration {
    scan_on_push = true                   # AWS scans every pushed image for CVEs
  }
}

# Keep only the 10 newest images so the registry doesn't grow forever
resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep last 10 images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 10
      }
      action = { type = "expire" }
    }]
  })
}
