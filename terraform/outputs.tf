output "ecr_repo_url" {
  description = "Where Jenkins pushes images"
  value       = aws_ecr_repository.app.repository_url
}

output "cluster_name" {
  value = aws_eks_cluster.this.name
}

output "cluster_endpoint" {
  value = aws_eks_cluster.this.endpoint
}

output "jenkins_url" {
  description = "Jenkins UI (wait ~5 min after apply). The IP changes if you stop/start the instance"
  value       = "http://${aws_instance.jenkins.public_ip}:8080"
}

output "sonarqube_url" {
  description = "SonarQube UI (first login admin / admin, you are asked to change it). Needs ~3 min after boot"
  value       = "http://${aws_instance.jenkins.public_ip}:9000"
}

output "jenkins_ssh" {
  value = "ssh -i <your-key>.pem ubuntu@${aws_instance.jenkins.public_ip}"
}

output "app_url" {
  description = "Public HTTPS address of the app (put this host in K8s/ingress.yaml)"
  value       = local.dns_enabled ? "https://${local.app_fqdn}" : "domain_name not set: use the ALB hostname: kubectl -n node-app get ingress"
}

output "ingress_host" {
  description = "Value to put in the two host fields of K8s/ingress.yaml"
  value       = local.dns_enabled ? local.app_fqdn : "(none: delete the host/tls parts of K8s/ingress.yaml)"
}

output "kubeconfig_command" {
  description = "Run this on your laptop to talk to the cluster"
  value       = "aws eks update-kubeconfig --name ${aws_eks_cluster.this.name} --region ${var.aws_region}"
}

output "bootstrap_hint" {
  description = "Run on the Jenkins server after the first pipeline run"
  value       = "export REPO_URL=https://github.com/<you>/<repo>.git; export DOMAIN_NAME=${var.domain_name}; ./scripts/bootstrap-cluster.sh"
}
