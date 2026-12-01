variable "aws_region" {
  type        = string
  description = "AWS region to deploy into"
  default     = "us-east-1"
}

variable "availability_zones" {
  type        = list(string)
  description = "AZs whose DEFAULT subnets are used (avoid us-east-1e: EKS control plane is not supported there)"
  default     = ["us-east-1a", "us-east-1b", "us-east-1c"]
}

variable "cluster_name" {
  type        = string
  description = "EKS cluster name (also used in subnet tags and in the Jenkinsfile)"
  default     = "devops-eks"
}

variable "ecr_repo_name" {
  type        = string
  description = "ECR repository name (must match ECR_REPO in the Jenkinsfile)"
  default     = "node-repo"
}

variable "key_name" {
  type        = string
  description = "Name of an EXISTING EC2 key pair for SSH access to Jenkins"
  default     = "cicdkey"
}

variable "instance_type" {
  type        = string
  description = "Jenkins server instance type"
  default     = "t3.large"                # 2 vCPU / 8 GB, cheaper than t2.xlarge and enough for Jenkins
}

variable "node_instance_type" {
  type        = string
  description = "EKS worker node instance type"
  default     = "t3.large"                # t3.medium (4 GB) is too tight for kube-prometheus-stack
}

variable "node_capacity_type" {
  type        = string
  description = "ON_DEMAND (default, stable) or SPOT (much cheaper, nodes can be reclaimed by AWS)"
  default     = "ON_DEMAND"

  validation {
    condition     = contains(["ON_DEMAND", "SPOT"], var.node_capacity_type)
    error_message = "node_capacity_type must be ON_DEMAND or SPOT."
  }
}

variable "kubernetes_version" {
  type        = string
  description = "EKS Kubernetes version. null = the current EKS default version"
  default     = null
}

variable "allowed_cidr" {
  type        = string
  description = "Your public IP in CIDR form, e.g. 102.89.1.2/32 (find it: curl ifconfig.me). Used for SSH, Jenkins UI and the EKS API"
  # no default on purpose: Terraform will ask you, so nobody opens SSH to the world by accident
}

variable "domain_name" {
  type        = string
  description = "A PUBLIC Route 53 hosted zone you own, e.g. example.com. Leave empty to skip HTTPS/DNS (the app is then reachable over HTTP on the ALB hostname)"
  default     = ""
}

variable "app_subdomain" {
  type        = string
  description = "Sub-domain for the app: <app_subdomain>.<domain_name>"
  default     = "app"
}

variable "lbc_iam_policy_url" {
  type        = string
  description = "Official IAM policy for the AWS Load Balancer Controller (downloaded at plan time)"
  default     = "https://raw.githubusercontent.com/kubernetes-sigs/aws-load-balancer-controller/main/docs/install/iam_policy.json"
}
