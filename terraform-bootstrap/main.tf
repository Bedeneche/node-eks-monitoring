# Run this ONCE, before the main Terraform. It creates the S3 bucket that will hold the
# main project's state file. (Its own tiny state stays local: it is the chicken-and-egg step.)
terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

variable "aws_region" {
  type    = string
  default = "us-east-1"
}

provider "aws" {
  region = var.aws_region
}

data "aws_caller_identity" "current" {}      # to build a globally unique bucket name from your account id

resource "aws_s3_bucket" "state" {
  bucket        = "tfstate-${data.aws_caller_identity.current.account_id}-${var.aws_region}"
  force_destroy = false                      # never delete a bucket that still holds state
}

# Keep every version of the state file, so a bad apply can be rolled back
resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled"
  }
}

# Encrypt state at rest (it can contain sensitive values)
resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# State must never be public
resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

output "state_bucket" {
  value = aws_s3_bucket.state.bucket
}

output "next_step" {
  value = "cd ../terraform && terraform init -backend-config=\"bucket=${aws_s3_bucket.state.bucket}\""
}
