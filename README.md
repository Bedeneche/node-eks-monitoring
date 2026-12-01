# End-to-end DevOps project: Node.js app on AWS EKS

A Node.js app that exposes Prometheus metrics, delivered through a full CI/CD and GitOps pipeline:

| Area | Tool |
|---|---|
| Infrastructure as code | Terraform (state in S3) |
| Source / CI | GitHub, Jenkins, Docker, SonarQube, Trivy, Amazon ECR |
| CD (GitOps) | Argo CD + Kustomize |
| Runtime | Amazon EKS (Kubernetes), HPA autoscaling |
| Public access | AWS Load Balancer Controller (ALB), ACM certificate (HTTPS), Route 53 + ExternalDNS |
| Observability | Prometheus, Alertmanager rules, Grafana dashboard (JSON) |

---

## 1. How it works

### The big picture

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
                                                           │  Ingress ──▶ ALB (HTTPS, ACM cert)           │
   Users ──https://app.yourdomain.com──▶ Route 53 ──▶ ALB ──▶ pods                                      │
                                                           │  ServiceMonitor / PrometheusRule / dashboard │
                                                           └───────────────┬──────────────────────────────┘
                                                                           │ scrape /metrics
                                                 Prometheus + Grafana + Alertmanager (namespace monitoring)
```

### Step by step: what happens when you push code

1. **You push** a change to GitHub.
2. **Jenkins notices it** (it checks GitHub every ~2 minutes) and starts the pipeline:
   1. **Test**: runs `npm test` inside a temporary Node container.
   2. **SonarQube**: scans the code for bugs, vulnerabilities and code smells. If the *quality gate* fails, the build stops.
   3. **Build**: builds the Docker image.
   4. **Trivy**: scans the image for known vulnerabilities and fails on fixable CRITICAL ones.
   5. **Push**: uploads the image to ECR with a unique tag like `42-a1b2c3d` (build number + git commit).
   6. **GitOps update**: edits two lines in `K8s/kustomization.yaml` (image name and tag), commits with the message `... [skip ci]` and pushes to GitHub.
3. **Argo CD** (running inside the cluster) sees the new commit within ~3 minutes, renders `K8s/` with Kustomize, and applies the difference. Kubernetes does a rolling update with no downtime.
4. **The pipeline never touches the cluster.** Git is the single source of truth: what is in `K8s/` is what runs. If someone changes the cluster by hand, Argo CD reverts it (*self-heal*). To roll back, revert the Git commit.
5. **The `[skip ci]` commit** is the loop guard: when Jenkins polls and sees its own commit it skips the build.

### How the app becomes reachable on HTTPS

- You write an **Ingress** (`K8s/ingress.yaml`) saying "host `app.yourdomain.com` → Service `node-app`".
- The **AWS Load Balancer Controller** sees the Ingress and creates a real **Application Load Balancer** in your default subnets. It finds the matching **ACM certificate** automatically (Terraform created and validated it), so the ALB serves HTTPS on 443 and redirects HTTP to HTTPS.
- **ExternalDNS** sees the same Ingress and creates the **Route 53** record pointing the host at the ALB.
- With `target-type: ip` the ALB sends traffic straight to the pod IPs.

### How the controllers get AWS permissions (no access keys anywhere)

- **Jenkins** uses an *IAM instance role* (push to ECR, describe the cluster, deploy as admin for the one-time bootstrap).
- **Load Balancer Controller** and **ExternalDNS** use *EKS Pod Identity*: Terraform maps the Kubernetes service account to an IAM role, so only that pod can use those permissions.

### How monitoring works

- The app counts requests and measures latency (`/metrics`).
- A **ServiceMonitor** tells Prometheus to scrape the app every 15 s. A **PrometheusRule** defines alerts (app down, 5xx > 5%, p95 latency > 500 ms).
- The **Grafana dashboard** (`K8s/dashboards/node-app-dashboard.json`) is turned into a ConfigMap by Kustomize; Grafana's sidecar loads it automatically. You can also import the JSON by hand (Grafana → Dashboards → New → Import).
- **metrics-server** (an EKS add-on) feeds CPU numbers to the **HPA**, which scales 2 to 5 pods above 60% CPU.

### How Terraform state is kept

`terraform-bootstrap/` creates a private, versioned, encrypted **S3 bucket** (run once). The main Terraform stores its state there and locks it with an S3 lock file (`use_lockfile`), so state is safe, shared and recoverable.

### Cost choices
Default VPC and default subnets (no NAT gateway, no custom VPC), no Elastic IP, one ALB, 2 × t3.large worker nodes. See section 7.

---

## 2. Repository layout

```
.
├── Jenkinsfile                      CI pipeline
├── app/                             application + Dockerfile + tests
├── K8s/                             what Argo CD deploys (Kustomize)
│   ├── kustomization.yaml           image tag (edited by Jenkins) + dashboard ConfigMap
│   ├── deployment.yaml service.yaml ingress.yaml hpa.yaml pdb.yaml
│   ├── service-monitor.yaml prometheus-rule.yaml
│   └── dashboards/node-app-dashboard.json     Grafana dashboard
├── gitops/applications/             Argo CD "Application" definitions (rendered by the bootstrap script)
│   ├── aws-load-balancer-controller.yaml  external-dns.yaml  monitoring.yaml  node-app.yaml
├── scripts/
│   ├── bootstrap-cluster.sh         one-time: install Argo CD and register the applications
│   └── teardown.sh                  clean removal before terraform destroy
├── terraform-bootstrap/main.tf      creates the S3 bucket for Terraform state (run once)
└── terraform/                       the infrastructure
    ├── provider.tf (S3 backend)  variables.tf  main.tf (default VPC lookup + ECR)
    ├── jenkins.tf  eks.tf  addons.tf (Pod Identity roles)  dns.tf (ACM certificate)
    ├── outputs.tf  script.sh (installs Jenkins, Docker, SonarQube, Trivy, kubectl, Helm)
    └── backend.hcl.example
```

### What each file does

**Application (`app/`)**
- `app.js`: Express server. `/` status page, `/health` for probes, `/metrics` for Prometheus. Middleware records `http_requests_total` and `http_request_duration_seconds` with method/route/status labels. Shuts down gracefully on SIGTERM.
- `app.test.js`: 3 tests (health, home page, metrics) with Node's built-in runner.
- `package.json` / `package-lock.json`: dependencies and exact versions (`npm ci`).
- `Dockerfile`: Node 22 Alpine, production dependencies only, runs as non-root UID 1001, with a health check.
- `.dockerignore`: keeps `node_modules`, tests and git data out of the image.

**Kubernetes (`K8s/`)**
- `kustomization.yaml`: lists the resources, sets the namespace `node-app`, **holds the image name/tag that Jenkins updates**, and generates the dashboard ConfigMap.
- `deployment.yaml`: pods, rolling update strategy, probes, resource limits, hardened security context. The image is the placeholder `node-app-image`, replaced by Kustomize.
- `service.yaml`: internal ClusterIP in front of the pods (label `app: node-app` is what Prometheus selects).
- `ingress.yaml`: public HTTPS entry through an ALB. **You edit the host here once.**
- `hpa.yaml`: autoscaling 2 to 5 pods. `pdb.yaml`: keeps at least 1 pod during node drains.
- `service-monitor.yaml`, `prometheus-rule.yaml`: scraping and alerts.

**GitOps (`gitops/applications/`)**: each file is an Argo CD *Application* ("deploy this chart/path here and keep it in sync"): the load balancer controller, ExternalDNS, the monitoring stack (kube-prometheus-stack) and the app itself (`path: K8s`).

**Scripts**
- `bootstrap-cluster.sh`: installs Argo CD with Helm, fills in the placeholders (repo URL, cluster, VPC, domain) and applies the Applications. After this, Argo CD installs everything else.
- `teardown.sh`: deletes the app first so the ALB and DNS record are removed before `terraform destroy`.

**Terraform**
- `terraform-bootstrap/main.tf`: S3 bucket (versioned, encrypted, not public) for state.
- `provider.tf`: provider versions and the S3 backend. `variables.tf`: inputs (`allowed_cidr` is required; `domain_name` enables HTTPS).
- `main.tf`: looks up the default VPC and default subnets (in the AZs you list), tags them for load balancers, creates the ECR repository (immutable tags, keep last 10).
- `jenkins.tf`: the Jenkins/SonarQube EC2 instance, its security group (SSH, 8080, 9000 from your IP only), IAM role and the rule letting it reach the EKS API privately.
- `eks.tf`: control plane (public API open only to your IP), managed node group, metrics-server add-on, Jenkins access entry.
- `addons.tf`: Pod Identity agent and the IAM roles for the load balancer controller and ExternalDNS.
- `dns.tf`: ACM certificate for `app.<domain>` and the DNS validation records (only when `domain_name` is set).
- `outputs.tf`: URLs and helper commands. `script.sh`: first-boot installer for the Jenkins server.

**Jenkinsfile**: described stage by stage in section 1.

---

## 3. Prerequisites

- An AWS account and a laptop with the **AWS CLI configured** (`aws sts get-caller-identity` works) and **Terraform ≥ 1.11**.
- An **EC2 key pair** (default name `sonarkey`; change `key_name` if yours differs) and its `.pem` file.
- A **GitHub repository** for this project (public is simplest, because Argo CD then needs no credentials) and a **Personal Access Token** with write access to it.
- *For HTTPS:* a domain with a **public Route 53 hosted zone**. No domain? Skip `domain_name`; the app is then served over HTTP on the ALB's hostname (see Troubleshooting).
- The default VPC must exist (`aws ec2 create-default-vpc` recreates it).

---

## 4. How to run it, step by step

**Step 1: push the project to GitHub**
```bash
git init && git add . && git commit -m "initial commit"
git branch -M main
git remote add origin https://github.com/<you>/<repo>.git
git push -u origin main
```

**Step 2: create the S3 bucket for Terraform state (once)**
```bash
cd terraform-bootstrap
terraform init && terraform apply
# note the output "state_bucket"
```

**Step 3: create the infrastructure**
```bash
cd ../terraform
terraform init -backend-config="bucket=<state_bucket>"
terraform apply \
  -var="allowed_cidr=$(curl -s ifconfig.me)/32" \
  -var="domain_name=yourdomain.com"          # omit this line if you have no domain
```
This takes about 15 to 20 minutes (EKS is the slow part). Save the outputs (`terraform output`).

**Step 4: set your domain in the Ingress, then commit**
Edit the two `app.example.com` lines in `K8s/ingress.yaml` to the value of `terraform output ingress_host`, then `git commit` and `git push`.

**Step 5: configure Jenkins and SonarQube** (wait ~5 min after step 3 for the first-boot script)
1. Open `jenkins_url`. Unlock with: `ssh -i key.pem ubuntu@<ip> sudo cat /var/lib/jenkins/secrets/initialAdminPassword`. Install the suggested plugins and create your admin user.
2. Open `sonarqube_url`, log in with `admin` / `admin`, change the password, then **My Account → Security → Generate Token** and copy it.
3. In Jenkins → *Manage Jenkins → Credentials → Global → Add credentials*:
   - Kind **Secret text**, ID `sonar-token`, secret = the SonarQube token.
   - Kind **Username with password**, ID `github-creds`, username = your GitHub username, password = your GitHub token.
4. *New Item → Pipeline*. Under **Pipeline**, choose *Pipeline script from SCM*, Git, your repo URL, branch `*/main`, script path `Jenkinsfile`. Save.

**Step 6: run the first build**
Click **Build Now**. When it is green, ECR contains your image and Git has a new commit `ci: deploy node-app <tag> [skip ci]` (pull it locally with `git pull`).

**Step 7: bootstrap the cluster (once)**
```bash
ssh -i key.pem ubuntu@<jenkins-ip>
git clone https://github.com/<you>/<repo>.git && cd <repo>
export REPO_URL=https://github.com/<you>/<repo>.git
export DOMAIN_NAME=yourdomain.com            # omit if no domain
./scripts/bootstrap-cluster.sh
```
It installs Argo CD and registers four applications. Watch them: `kubectl -n argocd get applications` (all should become *Synced / Healthy* within about 5 to 10 minutes).

**Step 8: verify everything**
```bash
kubectl -n node-app get pods,hpa,ingress        # 2 pods Running; ingress has an ALB address
kubectl -n monitoring get pods                  # Prometheus, Grafana, Alertmanager running
```
- Browse to **`https://app.yourdomain.com`** (DNS can take a few minutes the first time).
- **Argo CD UI:** on the Jenkins server run `kubectl -n argocd port-forward svc/argocd-server 8080:443`, and from your laptop `ssh -i key.pem -L 8080:localhost:8080 ubuntu@<ip>`, then open `https://localhost:8080` (user `admin`, password printed by the bootstrap script).
- **Prometheus targets:** `kubectl -n monitoring port-forward svc/prometheus-operated 9090` → http://localhost:9090/targets → `node-app` must be **UP**.
- **Grafana:** `kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80` → http://localhost:3000, user `admin`, password from `kubectl -n monitoring get secret monitoring-grafana -o jsonpath='{.data.admin-password}' | base64 -d`. Open the dashboard **Node App Overview**. **Change the Grafana password.**

**Step 9: test the whole loop**
1. Change something visible in `app/app.js` (for example the heading), commit and push.
2. Within ~2 minutes Jenkins builds; within ~3 more minutes Argo CD rolls out the new version. Refresh the site.
3. Generate load and watch the HPA scale:
   ```bash
   kubectl -n node-app run load --rm -it --image=busybox -- /bin/sh -c "while true; do wget -q -O- http://node-app/ >/dev/null; done"
   kubectl -n node-app get hpa -w
   ```

---

## 5. Cleaning up (same day: EKS, EC2 and the ALB are billed hourly)

```bash
# 1. On the Jenkins server (removes the ALB and DNS record first)
./scripts/teardown.sh

# 2. On your laptop
cd terraform && terraform destroy -var="allowed_cidr=<same>" -var="domain_name=<same or omit>"
# 3. Optional: remove the state bucket (it is protected from deletion; empty and delete it in the S3 console)
```

---

## 6. Troubleshooting

| Symptom | Likely cause and fix |
|---|---|
| `terraform init` complains about the backend | Pass the bucket: `-backend-config="bucket=<name>"`; Terraform must be ≥ 1.11. |
| Jenkins build fails at SonarQube | Wrong/missing `sonar-token` credential, or SonarQube still starting (give it 3 minutes). Quality gate failures show in the SonarQube UI. |
| Jenkins build fails at Trivy | A fixable CRITICAL vulnerability: update the base image or the dependency. |
| Pipeline cannot push to GitHub | `github-creds` token lacks write access, or the branch is protected. |
| Pods in `ImagePullBackOff` | The first Jenkins build has not run yet (the placeholder image is still in `kustomization.yaml`). Run the pipeline. |
| Ingress has no ADDRESS | Controller not ready or no permissions: `kubectl -n kube-system logs deploy/aws-load-balancer-controller`. Check the Pod Identity association exists in Terraform. |
| Browser shows a certificate warning | The Ingress host does not match the ACM certificate domain (`terraform output ingress_host`). |
| Domain does not resolve | ExternalDNS logs: `kubectl -n external-dns logs deploy/external-dns`; confirm `DOMAIN_NAME` matches your hosted zone. |
| Node App Overview dashboard missing | `kubectl -n node-app get cm node-app-dashboard` should exist with label `grafana_dashboard=1`; restart the Grafana pod. |
| `node-app` target is DOWN/missing in Prometheus | Check the Service has label `app: node-app` and the ServiceMonitor is in namespace `node-app`. |
| HPA shows `<unknown>` | metrics-server add-on not ready yet: `kubectl -n kube-system get pods`. |
| `terraform destroy` hangs on network pieces | An ALB/target group was left behind: delete the Ingress first (`teardown.sh`), then retry. |

**No domain? HTTP only.** In `K8s/ingress.yaml` delete the `tls:` block, the `host:` line, and the annotations `listen-ports` and `ssl-redirect`. Skip `DOMAIN_NAME`. After sync, the app is at `http://<ALB hostname>` (`kubectl -n node-app get ingress`).

---

## 7. Cost and security notes

- **Biggest items:** EKS control plane (about $0.10/h), 2 × t3.large nodes, the Jenkins/SonarQube t3.large, one ALB (about $16 to $25/month). Use `-var="node_capacity_type=SPOT"` for cheaper nodes.
- **Saved by design:** no NAT gateway (about $32/month), no Elastic IP, no second load balancer.
- AWS bills about $0.005/h per public IPv4 address (Jenkins, the 2 nodes, the ALB): a few dollars a month.
- **Jenkins IP changes** after a stop/start; run `terraform output jenkins_url`. Jenkins reaches the cluster over the private endpoint, so nothing else breaks.
- Worker nodes are in public subnets (to avoid a NAT). They accept no inbound traffic from the internet except via the ALB. Production would use private nodes with a NAT.
- SSH, Jenkins (8080) and SonarQube (9000) are open **only to your IP** (`allowed_cidr`); the EKS public API likewise. Update the variable and re-apply if your IP changes.
- Argo CD and Grafana are reachable only through port-forward, never publicly.
- Pods run non-root, read-only filesystem, no privilege escalation; images are scanned (Trivy) and ECR tags are immutable.
- The load balancer controller's IAM policy is downloaded from the official repository's `main` branch at plan time (`lbc_iam_policy_url`); pin it to a release tag for stricter control.
- Chart versions in `gitops/applications/` use `*` / `1.*`: pin exact versions once everything works.

## 8. Ideas to extend
Argo CD notifications to Slack, a separate config repository for manifests, private nodes + NAT, OWASP Dependency-Check, Argo Rollouts (canary), Karpenter.
