terraform {
  required_version = ">= 1.11"            # 1.11+ for S3 native state locking (use_lockfile)

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    http = {
      source  = "hashicorp/http"          # downloads the load balancer controller's IAM policy
      version = "~> 3.4"
    }
  }

  # REMOTE STATE in S3 (bucket created by ../terraform-bootstrap).
  # The bucket name is passed at init time so it is not hard-coded:
  #   terraform init -backend-config="bucket=<state_bucket output of terraform-bootstrap>"
  backend "s3" {
    key          = "node-eks-monitoring/terraform.tfstate"   # path of the state file inside the bucket
    region       = "us-east-1"
    use_lockfile = true                   # lock via a .tflock object in S3 (no DynamoDB table needed)
    encrypt      = true
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {                          # added to every taggable resource
    tags = {
      Project   = "node-eks-monitoring"
      ManagedBy = "terraform"
    }
  }
}
