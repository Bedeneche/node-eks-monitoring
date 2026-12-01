# End-to-end DevOps project: Node.js app on AWS EKS

A Node.js app that exposes Prometheus metrics, delivered by a full CI/CD + GitOps pipeline on AWS.
Everything is built with code: Terraform creates the infrastructure, Jenkins builds and scans the app,
Argo CD deploys it, and Prometheus + Grafana watch it.

| Area | Tool |
|---|---|
| Infrastructure as code | Terraform (state stored in S3) |
| Source and CI | GitHub, Jenkins, Docker, SonarQube, Trivy, Amazon ECR |
| CD (GitOps) | Argo CD + Kustomize |
| Runtime | Amazon EKS (Kubernetes) with HPA autoscaling |
| Public access | AWS Load Balancer Controller (ALB). HTTPS with ACM + Route 53 is optional |
| Observability | Prometheus, alert rules, Grafana dashboard (JSON) |

> New to projects like this? Read [docs/PROJECT-CHECKLIST.md](docs/PROJECT-CHECKLIST.md): what to check at every layer, and how to debug.

## Contents
1. [What the finished project looks like](#1-what-the-finished-project-looks-like) (screenshots)
2. [How it works](#2-how-it-works)
3. [Repository layout](#3-repository-layout)
4. [Prerequisites](#4-prerequisites)
5. [Step-by-step runbook](#5-step-by-step-runbook)
6. [Problems we hit and how they were fixed](#6-problems-we-hit-and-how-they-were-fixed)
7. [Clean up](#7-clean-up)
8. [Cost and security notes](#8-cost-and-security-notes)
9. [Next improvements](#9-next-improvements)

---

## 1. What the finished project looks like

Real screenshots from the running project. First the result, then the pieces in the order they are built.

### The running application

**The app is live on the EKS cluster**, deployed by Argo CD from Git and served through the load balancer. The green badge and the Health and Metrics links come from `app.js`.

![The DevOps Monitoring App running on EKS](docs/images/00-app-running.png)

### Infrastructure (Terraform)

**Terraform state is stored remotely in S3** (bucket created by `terraform-bootstrap`, versioned and encrypted). The folder `node-eks-monitoring/` holds the state file of the main project.

![S3 bucket holding the Terraform state](docs/images/01-s3-terraform-state.png)

**Three EC2 instances are running**: one `jenkins` server (also hosts SonarQube) and two `eks` worker nodes, in different availability zones, all passing 3/3 status checks.

![EC2 instances: Jenkins server and two EKS worker nodes](docs/images/02-ec2-jenkins-and-eks-nodes.png)

**The EKS cluster `devops-eks` is Active.**

![EKS cluster devops-eks Active](docs/images/03-eks-cluster-active.png)

### CI (Jenkins, SonarQube, Trivy, ECR)

**Pipeline history.** Each red run was a real problem found by the pipeline and fixed (see section 6). Run #8 is the first fully green run. Runs #9 to #11 take 7 seconds because they are the pipeline's own GitOps commits, skipped on purpose by the `[skip ci]` guard.

![Jenkins pipeline stage history](docs/images/04-jenkins-pipeline-history.png)

**The last lines of build #8**: the image was pushed and the new tag was committed to Git. From here Argo CD takes over.

![Jenkins build 8 console, image pushed and committed](docs/images/05-jenkins-build-8-gitops-commit.png)

**The images in ECR**, one per successful build, tagged `<build number>-<git commit>`. Image `8-1b258d2` shows a "last pulled" time, which proves the EKS nodes pulled it.

![ECR repository with three image tags](docs/images/06-ecr-images.png)

**SonarQube quality gate: Passed.** The project analysed 116 lines of JavaScript and Docker code.

![SonarQube project, quality gate passed](docs/images/07-sonarqube-quality-gate-passed.png)

**SonarQube found 2 real security findings**, even though the gate passed (the default gate only judges *new* code). See "Optional hardening" in section 6.

![SonarQube issues list](docs/images/08-sonarqube-issues.png)

### Monitoring (Prometheus, Grafana)

**Prometheus target health.** Prometheus is scraping the monitoring stack (Grafana and Alertmanager shown). Scroll down on this page to find `serviceMonitor/node-app/node-app-sm`, which should list both app pods as UP.

![Prometheus target health](docs/images/09-prometheus-targets.png)

**The Grafana dashboard "Node App Overview"** loaded automatically from Git. It shows requests per second by status code (the `404` line is the browser asking for `/favicon.ico`), latency percentiles (p50 about 2.5 ms, p99 about 5 ms), CPU and memory per pod.

![Grafana Node App Overview dashboard](docs/images/10-grafana-node-app-dashboard.png)

---

## 2. How it works

```
                    CI  (Jenkins server, EC2)                         CD  (inside EKS)
 ┌────────┐  push  ┌─────────────────────────────────────────┐  commit ┌──────────┐ watches ┌──────────┐
 │Developer├──────▶│ test → SonarQube gate → build → Trivy → │────────▶│  GitHub  │◀────────│ Argo CD  │
 └────────┘        │ push image to ECR → update image tag    │ (tag)   │   repo   │         └────┬─────┘
                   └───────────────┬─────────────────────────┘         └──────────┘              │ applies K8s/
                                   │ image                                                       ▼
                              ┌────▼────┐   pulls image    ┌──────────────────────────────────────────────┐
                              │   ECR   │─────────────────▶│ EKS: namespace node-app                      │
                              └─────────┘                  │  Deployment (2-5 pods, HPA) ─ Service        │
                                                           │  Ingress ──▶ ALB (public address)            │
        Users ──http://<alb-address>──▶ ALB ──▶ pods       │  ServiceMonitor / PrometheusRule / dashboard │
                                                           └───────────────┬──────────────────────────────┘
                                                                           │ scrape /metrics
                                                 Prometheus + Grafana + Alertmanager (namespace monitoring)
```

### What happens when you push code
1. You push a change to GitHub.
2. Jenkins notices (it checks GitHub about every 2 minutes) and runs the pipeline:
   1. **Test**: `npm test` in a temporary Node container.
   2. **SonarQube**: code analysis. The build stops if the quality gate fails.
   3. **Build**: Docker image.
   4. **Trivy**: image vulnerability scan. The build stops on a fixable CRITICAL finding.
   5. **Push**: image to ECR with a unique tag such as `8-1b258d2`.
   6. **GitOps update**: Jenkins edits two lines in `K8s/kustomization.yaml` (image name and tag) and commits with `[skip ci]`.
3. **Argo CD** sees the new commit within about 3 minutes and deploys it with a zero-downtime rolling update.
4. **Jenkins never touches the cluster.** Git is the single source of truth. Manual `kubectl` changes are reverted by Argo CD (self-heal). Rolling back means reverting a Git commit.
5. The `[skip ci]` commit is the loop guard: Jenkins sees its own commit and skips the build.

### How permissions work (no access keys stored anywhere)
- **Jenkins** uses an IAM role on its EC2 instance (push to ECR, describe the cluster, admin on the cluster for the one-time bootstrap).
- **Load Balancer Controller** (and ExternalDNS if you use a domain) use EKS Pod Identity: Terraform maps a Kubernetes service account to an IAM role.

### How monitoring works
- The app counts requests and measures latency at `/metrics`.
- A **ServiceMonitor** tells Prometheus to scrape the app every 15 seconds. A **PrometheusRule** defines alerts (app down, 5xx above 5%, p95 latency above 500 ms).
- The dashboard JSON (`K8s/dashboards/node-app-dashboard.json`) becomes a ConfigMap; Grafana's sidecar loads it automatically.
- **metrics-server** feeds CPU numbers to the **HPA**, which scales 2 to 5 pods above 60% CPU.

---

## 3. Repository layout

```
.
├── Jenkinsfile                      CI pipeline
├── app/                             application, Dockerfile, tests
├── K8s/                             what Argo CD deploys (Kustomize)
│   ├── kustomization.yaml           image tag (edited by Jenkins) + dashboard ConfigMap
│   ├── deployment.yaml service.yaml ingress.yaml hpa.yaml pdb.yaml
│   ├── service-monitor.yaml prometheus-rule.yaml
│   └── dashboards/node-app-dashboard.json
├── gitops/applications/             Argo CD "Application" definitions (rendered by the bootstrap script)
├── scripts/
│   ├── bootstrap-cluster.sh         one-time: install Argo CD, register the applications
│   └── teardown.sh                  clean removal before terraform destroy
├── terraform-bootstrap/             creates the S3 bucket for Terraform state (run once)
├── terraform/                       the infrastructure
└── docs/
    ├── PROJECT-CHECKLIST.md         what to check in every project like this
    ├── ingress-https.yaml.example   HTTPS version of the Ingress (needs a domain)
    └── images/                      screenshots used in this README
```

### What each part does
- **`app/`**: Express server with `/` (status page), `/health` (probes) and `/metrics` (Prometheus). Middleware records request counts and latency by method, route and status. 3 tests with Node's built-in runner. The `Dockerfile` uses Node 22 Alpine, production dependencies only, runs as non-root UID 1001, and removes npm from the final image.
- **`K8s/`**: Deployment (rolling updates, probes, limits, hardened security context), Service (ClusterIP), Ingress (ALB), HPA (2 to 5 pods), PodDisruptionBudget, ServiceMonitor and alert rules. `kustomization.yaml` holds the image name and tag that Jenkins updates.
- **`gitops/applications/`**: Argo CD Applications for the load balancer controller, the monitoring stack, the app and (optionally) ExternalDNS.
- **`scripts/`**: `bootstrap-cluster.sh` installs Argo CD and registers the Applications. `teardown.sh` removes the ALB cleanly before `terraform destroy`.
- **`terraform-bootstrap/`**: S3 bucket (versioned, encrypted, private) for state.
- **`terraform/`**: default VPC lookup and ECR (`main.tf`), Jenkins/SonarQube EC2 and IAM (`jenkins.tf`), EKS cluster, nodes and add-ons (`eks.tf`), Pod Identity roles (`addons.tf`), optional ACM certificate (`dns.tf`), outputs, and the first-boot installer `script.sh`.
- **`Jenkinsfile`**: Checkout, Test, SonarQube, Build, Trivy, Push to ECR, Update GitOps manifest.

---

## 4. Prerequisites

- An AWS account, the **AWS CLI configured** (`aws sts get-caller-identity` works), **Terraform 1.11 or newer**, `kubectl`, and Git.
- An **EC2 key pair** (the default name is `sonarkey`; use `-var="key_name=..."` for yours) and its `.pem` file.
- A **GitHub repository** (public is simplest) and a **Personal Access Token** (classic, `repo` scope).
- *Optional, for HTTPS:* a domain with a public Route 53 hosted zone. Without one the app is served over HTTP on the ALB address.
- Set an **AWS billing alert** before you start.

---

## 5. Step-by-step runbook

Each step ends with a **Check**. Do not move on until it passes.

**Step 1. Push the project to GitHub**
```bash
git init && git add . && git commit -m "initial commit"
git branch -M main
git remote add origin https://github.com/<you>/<repo>.git
git push -u origin main
```
Check: the files are visible on GitHub.

**Step 2. Create the Terraform state bucket (once)**
```bash
cd terraform-bootstrap
terraform init
terraform validate
terraform apply            # type yes; note the state_bucket output
```
Check: the bucket exists in S3 (screenshot 1 shows it after the main apply).

**Step 3. Create the infrastructure**
```bash
cd ../terraform
terraform init -backend-config="bucket=<state_bucket>"
terraform validate
terraform plan  -var="allowed_cidr=$(curl -4 -s ifconfig.me)/32"
terraform apply -var="allowed_cidr=$(curl -4 -s ifconfig.me)/32"      # about 15 to 20 minutes
```
Add `-var="domain_name=yourdomain.com"` only if you have a Route 53 domain. Always run `plan` first and read it.
Check: `terraform output` prints the Jenkins and SonarQube URLs. EC2 shows 3 running instances, EKS shows **Active** (screenshots 2 and 3).

**Step 4. Connect kubectl and check the cluster**
```bash
aws eks update-kubeconfig --name devops-eks --region us-east-1
kubectl get nodes
kubectl -n kube-system get pods
```
Check: 2 nodes `Ready`; coredns, aws-node, kube-proxy, eks-pod-identity-agent and metrics-server all `Running`.

**Step 5. Set up Jenkins and SonarQube** (wait about 5 minutes after Step 3 for first boot)
```bash
ssh -i <key>.pem ubuntu@<jenkins-ip>
sudo tail -f /var/log/cloud-init-output.log          # wait for "finished"
sudo cat /var/lib/jenkins/secrets/initialAdminPassword
```
1. Open Jenkins (`:8080`), unlock it, install the suggested plugins, create your admin user.
2. Open SonarQube (`:9000`), log in with `admin` / `admin`, change the password, then **My Account → Security → Generate Token**.
3. In Jenkins, **Manage Jenkins → Credentials → Global → Add Credentials**:
   - Kind **Secret text**, ID `sonar-token` (the SonarQube token).
   - Kind **Username with password**, ID `github-creds` (your GitHub username and your **token** as the password). Do **not** choose the "GitHub App" kind.
4. **New Item → Pipeline → Pipeline script from SCM**, Git, your repo URL, branch `*/main`, script path `Jenkinsfile`.

Check: the job exists and is enabled.

**Step 6. Run the first build**
Click **Build Now** (not Replay).
Check: every stage is green (screenshot 4, run #8). ECR has the image (screenshot 6). GitHub has a commit `ci: deploy node-app <tag> [skip ci]`, and `K8s/kustomization.yaml` shows your ECR address (`git pull`, then `grep -A2 newName K8s/kustomization.yaml`). SonarQube shows **Passed** (screenshot 7).

**Step 7. Set the Ingress**
- **No domain (what this project uses):** `K8s/ingress.yaml` is already HTTP-only. Nothing to change.
- **With a domain:** copy `docs/ingress-https.yaml.example` over `K8s/ingress.yaml` and replace both `app.example.com` with `terraform output ingress_host`.

Commit with `[skip ci]` in the message (a manifest-only change needs no new image) and push.

**Step 8. Bootstrap the cluster (once, on the Jenkins server)**
```bash
ssh -i <key>.pem ubuntu@<jenkins-ip>
git clone https://github.com/<you>/<repo>.git && cd <repo>
export REPO_URL=https://github.com/<you>/<repo>.git
export DOMAIN_NAME=yourdomain.com        # skip this line if you have no domain
bash scripts/bootstrap-cluster.sh
```
It installs Argo CD, registers the Applications and prints the Argo CD admin password.
Check (from your laptop):
```bash
kubectl -n argocd get applications          # all Synced and Healthy after 5 to 10 minutes
kubectl -n node-app get pods,hpa,ingress    # 2 pods Running, HPA shows a CPU %, Ingress has an ADDRESS
kubectl -n monitoring get pods              # Prometheus, Grafana, Alertmanager, operator, exporters Running
```
Open `http://<ingress ADDRESS>` after 2 to 3 minutes: you should see the "DevOps Monitoring App" page (see the first screenshot).

**Step 9. Check monitoring**
```bash
kubectl -n monitoring port-forward svc/prometheus-operated 9090
```
Open http://localhost:9090/targets: `serviceMonitor/node-app/node-app-sm` must show both pods **UP** (screenshot 9).
Create traffic, then open Grafana:
```bash
for i in $(seq 1 300); do curl -s -o /dev/null http://<ingress ADDRESS>/; done
kubectl -n monitoring get secret monitoring-grafana -o jsonpath='{.data.admin-password}' | base64 -d; echo
kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80
```
Open http://localhost:3000 (user `admin`), then **Dashboards → Node App Overview** (screenshot 10). Change the Grafana password.

**Step 10. Test the whole loop and autoscaling**
1. Change the heading in `app/app.js`, run `npm test`, commit and push.
2. Within about 2 minutes Jenkins builds; about 3 minutes later Argo CD rolls it out. Refresh the page.
3. Autoscaling:
```bash
kubectl -n node-app get hpa -w
kubectl -n node-app run load --rm -it --image=busybox -- /bin/sh -c 'for i in 1 2 3 4 5; do (while true; do wget -q -O- http://node-app/ >/dev/null; done) & done; wait'
```
Check: CPU rises above 60% and replicas climb toward 5, then fall back after about 5 minutes.

---

## 6. Problems we hit and how they were fixed

These are real errors from building this project. Each one taught a lesson.

| # | Where | Symptom | Cause and fix |
|---|---|---|---|
| 1 | Terraform | `No configuration files` | `terraform` commands only work **inside** a folder with `.tf` files. `cd` into `terraform-bootstrap` or `terraform`. |
| 2 | Terraform | `Missing required provider` | Run `terraform init` **before** `validate`, `plan` or `apply`. |
| 3 | Terraform | Prompt `bucket / Enter a value` | The backend bucket name is passed at init: `terraform init -backend-config="bucket=<name>"`. Run `terraform-bootstrap` first. |
| 4 | Terraform | Prompt `var.allowed_cidr` | It is required on purpose. Pass `-var="allowed_cidr=$(curl -4 -s ifconfig.me)/32"`. |
| 5 | SSH | `Permission denied (publickey)` | Typo in the key path (`Download` instead of `Downloads`), so no key was sent. |
| 6 | SonarQube | Login rejected | A trailing space in the username field. Test with `curl -u admin:admin localhost:9000/api/authentication/validate`. |
| 7 | Jenkins | `Oops! ... is not buildable` | The job was disabled, and Replay was used. Enable the job and use **Build Now**. |
| 8 | Jenkins | `Could not find credentials entry with ID 'sonar-token'` | The credential did not exist yet. Create it with the exact ID. |
| 9 | Sonar scanner | `AccessDeniedException /tmp/.scannerwork` | The scanner container user could not write its default folder. Fixed with `-Dsonar.working.directory=/tmp/scanner-work`. |
| 10 | Trivy | 2 CRITICAL findings, build stopped | `proxy-addr` (app dependency): fixed with `npm update proxy-addr && npm audit fix`. `cross-spawn` (inside npm in the base image): fixed by removing npm from the final image. The gate did its job. |
| 11 | Jenkins | `Couldn't parse private key for GitHub app` | `github-creds` was created with the wrong **Kind** ("GitHub App"). Recreate it as **Username with password**. |
| 12 | Jenkins | Builds #9 to #11 take 7 seconds | Expected. They are the pipeline's own `[skip ci]` commits. |
| 13 | Argo CD | `monitoring` shows `OutOfSync` right after install | The stack was still settling. It turned Synced after a few minutes. |
| 14 | Grafana | `ChunkLoadError`, panels "No data" | `kubectl port-forward` dropped requests. Restart the port-forward, hard-refresh, and generate some traffic. |

### Optional hardening (from the two SonarQube findings in screenshot 8)
- **`app.js`, "framework discloses version information":** add one line after `const app = express();`
  ```js
  app.disable("x-powered-by");
  ```
- **`Dockerfile`, "copying recursively might add sensitive data":** copy only what the app needs. Replace `COPY --chown=appuser:appgroup . .` with
  ```dockerfile
  COPY --chown=appuser:appgroup app.js ./
  ```
  (`.dockerignore` already keeps `node_modules`, tests and git data out.)

A passing quality gate does **not** mean there are no issues. Read the issue list.

---

## 7. Clean up

Do this the same day. EKS, the EC2 instances and the ALB are billed hourly.
```bash
# 1. On the Jenkins server, in the repo folder (removes the ALB first)
bash scripts/teardown.sh

# 2. On your laptop
cd terraform
terraform destroy -var="allowed_cidr=<same value you used>"
```
Then confirm nothing is left (see the cost section of [docs/PROJECT-CHECKLIST.md](docs/PROJECT-CHECKLIST.md)). The state bucket is protected from deletion; empty and delete it in the S3 console if you want it gone.

---

## 8. Cost and security notes

- **Biggest items:** EKS control plane (about $0.10 per hour), 2 worker nodes and the Jenkins/SonarQube server (all `t3.large`), and one ALB. Use `-var="node_capacity_type=SPOT"` for cheaper nodes.
- **Saved by design:** no NAT gateway, no Elastic IP, default VPC.
- Every public IPv4 address costs about $0.005 per hour (Jenkins, 2 nodes, the ALB).
- **The Jenkins IP changes** after a stop and start. Run `terraform output jenkins_url`.
- Worker nodes are in public subnets and accept no inbound internet traffic except through the ALB. Production would use private nodes with a NAT.
- SSH, Jenkins (8080) and SonarQube (9000) are open **only to your IP**. If your ISP changes your IP, update `allowed_cidr` and run `terraform apply`.
- Argo CD and Grafana are reachable only through `kubectl port-forward`.
- Pods run as non-root with a read-only filesystem. Images are scanned (Trivy) and ECR tags are immutable.
- Keep tokens (GitHub, SonarQube, Argo CD, Grafana) out of Git and out of chats.
- **Before you publish screenshots:** several show your AWS account ID and server IP. These are not credentials, but crop or blur them if you prefer.
- Chart versions in `gitops/applications/` use `*` and `1.*`. Pin exact versions once everything works.

## 9. Next improvements
HTTPS with a domain (ACM + Route 53 + ExternalDNS, already prepared in Terraform), Argo CD notifications to Slack, a separate config repository for manifests, private nodes with a NAT, OWASP Dependency-Check, Argo Rollouts (canary), Karpenter.
