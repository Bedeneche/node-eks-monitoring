#!/bin/bash
# user_data: runs ONCE as root at the first boot of the Jenkins EC2 instance.
# FIX: duplicate shebang removed; added strict mode so a failure is not silently ignored.
set -euxo pipefail                         # stop on error, undefined var, or failed pipe; print each command
export DEBIAN_FRONTEND=noninteractive      # never ask interactive questions during apt installs

# --- Java + fonts (Jenkins needs a JRE) ---
apt-get update
apt-get install -y fontconfig openjdk-21-jre curl unzip gnupg ca-certificates

# --- Jenkins (official stable repo) ---
mkdir -p /etc/apt/keyrings
wget -O /etc/apt/keyrings/jenkins-keyring.asc https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key
echo "deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" \
  > /etc/apt/sources.list.d/jenkins.list
apt-get update
apt-get install -y jenkins

# --- Docker (Jenkins builds images with it) ---
apt-get install -y docker.io
usermod -aG docker jenkins                 # let the jenkins user run docker without sudo
systemctl enable --now docker

# --- AWS CLI v2 (official installer; FIX: no snap, which can be flaky in cloud-init) ---
curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o /tmp/awscliv2.zip
unzip -q /tmp/awscliv2.zip -d /tmp
/tmp/aws/install
rm -rf /tmp/aws /tmp/awscliv2.zip

# --- kubectl (latest stable; keep within one minor version of the cluster) ---
KUBECTL_VERSION="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"
curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl"
chmod +x /usr/local/bin/kubectl

# --- Helm ---
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

# --- Trivy (image vulnerability scanner used by the pipeline). "|| true": optional, don't fail the whole boot ---
(
  curl -fsSL https://aquasecurity.github.io/trivy-repo/deb/public.key | gpg --dearmor -o /usr/share/keyrings/trivy.gpg
  echo "deb [signed-by=/usr/share/keyrings/trivy.gpg] https://aquasecurity.github.io/trivy-repo/deb generic main" \
    > /etc/apt/sources.list.d/trivy.list
  apt-get update
  apt-get install -y trivy
) || echo "WARNING: trivy install failed, install it manually later"

# --- SonarQube Community (code quality server) running as a container on this machine ---
# SonarQube's search engine requires this kernel setting (and it must survive reboots)
sysctl -w vm.max_map_count=262144
echo "vm.max_map_count=262144" > /etc/sysctl.d/99-sonarqube.conf
(
  docker run -d --name sonarqube --restart unless-stopped \
    -p 9000:9000 \
    -v sonarqube_data:/opt/sonarqube/data \
    -v sonarqube_extensions:/opt/sonarqube/extensions \
    -v sonarqube_logs:/opt/sonarqube/logs \
    sonarqube:community
) || echo "WARNING: could not start SonarQube, start it manually later"

# --- Restart Jenkins so it picks up the docker group ---
systemctl restart jenkins
systemctl status docker --no-pager || true
