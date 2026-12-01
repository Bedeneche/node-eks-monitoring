# What to check in every DevOps project like this

A reusable guide. For **every** layer ask three questions:

1. **What should exist now?** (a resource, a pod, a commit, a green stage)
2. **How do I prove it?** (one command or one screen)
3. **What breaks later if it is missing or wrong?**

If you cannot answer question 2, you do not yet know whether that layer works. Do not move on.

---

## The golden debugging method

1. **Find the layer** where it broke (Terraform, server, pipeline, registry, cluster, GitOps, app, monitoring).
2. **Read the first error**, not the last. Scroll up to the first `ERROR`, `Error:` or red stage. Everything after it is usually a consequence.
3. **Reproduce it with one command** at that layer (see the cheat sheet at the bottom).
4. **Fix at the source** (the file in Git), not by hand on the server. Hand fixes are lost and Argo CD reverts them.
5. **Run again** and confirm the proof from question 2.
6. **Write the lesson down** (one line: symptom, cause, fix). That table becomes your README and your interview stories.

Common root causes, in the order to suspect them: **typo or wrong name** → **wrong folder or order of commands** → **missing credential or wrong credential type** → **permissions (IAM or file)** → **your IP changed** → **resource not ready yet (just wait)** → **real bug in code**.

---

## 0. Before you start
- [ ] A **billing alert** is set in AWS.
- [ ] `aws sts get-caller-identity` shows the **account you expect**.
- [ ] Tool versions are right: `terraform version`, `kubectl version --client`, `git --version`.
- [ ] **No secrets in Git**: `git status`, `.gitignore` covers `*.tfstate`, `.terraform/`, `node_modules/`, `*.pem`, `.env`.
- [ ] You know your **cleanup plan** before you create anything.

## 1. Terraform (infrastructure as code)
Always the same order: `init` → `validate` → `plan` → `apply`.
- [ ] You are **inside the right folder** (`ls *.tf` shows files).
- [ ] `terraform plan` was **read, not skipped**: how many `+ create`? Any `- destroy` you did not expect? Any `~ change` on things you did not touch?
- [ ] Remote state exists (S3) and has **locking**. The state file is never committed to Git.
- [ ] `terraform output` gives you the values you need (URLs, names).
- [ ] The **console agrees** with Terraform (EC2 running, EKS Active, ECR repo exists).
- [ ] Any variable that is "required with no default" (for example `allowed_cidr`) is a **deliberate safety choice**, not an error.

Red flags: `Missing required provider` (forgot `init`), `AccessDenied` (IAM user lacks a permission), a plan that wants to destroy EKS or databases.

## 2. Network and security
- [ ] Security groups open SSH, Jenkins and SonarQube **only to your IP** (never `0.0.0.0/0`).
- [ ] No access keys on servers: use **IAM roles**.
- [ ] Secrets live in **Jenkins credentials**, never in the Jenkinsfile, Dockerfile or Git.
- [ ] You know **which things are public** (the ALB) and which are private (Argo CD, Grafana, Prometheus via port-forward).
- [ ] Your IP changed? Then SSH and the Kubernetes API stop working: update `allowed_cidr` and re-apply.

## 3. The Jenkins server
- [ ] First-boot script finished: `sudo tail -20 /var/log/cloud-init-output.log` ends with "finished".
- [ ] Services are up: `sudo systemctl status jenkins`, `sudo docker ps` (SonarQube container `Up`).
- [ ] Tools exist: `aws --version`, `docker --version`, `kubectl version --client`, `helm version`, `trivy --version`.
- [ ] Disk is not full: `df -h /` (Docker images are big; the pipeline prunes them).
- [ ] The **public IP changes** after a stop and start: `terraform output jenkins_url`.

## 4. The CI pipeline (Jenkins)
Know **what each stage proves**:

| Stage | Proves | If it fails, look at |
|---|---|---|
| Checkout | Jenkins can read your repo and the right commit | repo URL, branch name, credentials |
| Test | The code works | the test output, the first failing test |
| SonarQube | Code quality and security gate | the project page in SonarQube, token |
| Build | The Dockerfile is valid | the first failing Dockerfile step |
| Trivy | The image has no fixable critical vulnerabilities | the table: which library, which fixed version |
| Push to ECR | Jenkins can authenticate to the registry | IAM role, region, repo name |
| Update GitOps | Jenkins can write to Git | `github-creds` kind and token scope |

- [ ] **Credential IDs match exactly** what the Jenkinsfile asks for (`sonar-token`, `github-creds`) and have the right **Kind**.
- [ ] You use **Build Now**, not Replay (Replay re-runs an old script).
- [ ] When something fails, you open **Console Output**, find the **first** `ERROR`, and read the 10 lines above it.
- [ ] A **green run** produces three proofs: image in ECR, a new Git commit, and `K8s/kustomization.yaml` updated.
- [ ] Short 7-second runs with "[skip ci]" are the **loop guard**, not a problem.
- [ ] The **stage history** is a diary: each red stage points to the layer that was wrong.

## 5. Container registry (ECR)
- [ ] The new tag exists (`<build>-<commit>`), tags are immutable.
- [ ] "Last pulled at" is filled in after deploying: the cluster really pulled it.
- [ ] Scan on push and a lifecycle policy are on.

## 6. The Kubernetes cluster
```bash
kubectl get nodes                      # all Ready
kubectl -n kube-system get pods        # all Running
kubectl get namespaces
```
- [ ] Node count matches what you asked for. Nodes are in different availability zones.
- [ ] System pods Running: coredns, aws-node, kube-proxy, metrics-server, pod-identity-agent.
- [ ] `kubectl` from your laptop works (your IP is allowed on the API).

## 7. GitOps (Argo CD)
```bash
kubectl -n argocd get applications
kubectl -n argocd describe application <name>
```
- [ ] Every application is **Synced** and **Healthy**.
- [ ] `OutOfSync` right after an install is often just settling. Wait, then check **which objects** differ before reacting.
- [ ] **Git is the truth.** If the cluster and Git disagree, change Git. Never fix by hand.
- [ ] To roll back: **revert the Git commit**; Argo CD does the rest.
- [ ] The first deploy only works after the first successful pipeline run (the image tag must exist).

## 8. The application
```bash
kubectl -n <ns> get pods,svc,ingress,hpa
kubectl -n <ns> logs deploy/<name> --tail=50
kubectl -n <ns> describe pod <pod>      # read the Events section at the bottom
```
- [ ] Pods are `Running` with `READY 1/1`.
- [ ] Pod statuses mean: `ImagePullBackOff` (image or registry access), `CrashLoopBackOff` (app crashes: read logs), `Pending` (no room or a scheduling problem: read Events).
- [ ] The Ingress has an **ADDRESS**. Give the ALB 2 to 3 minutes, then `curl` it.
- [ ] Test `/`, `/health`, `/metrics`.
- [ ] Resource requests and limits are set (the autoscaler needs CPU requests).

## 9. Monitoring and alerts
- [ ] **Prometheus Targets** page: your app's ServiceMonitor shows all pods **UP**.
- [ ] `up{job="node-app"}` returns `1` for each pod.
- [ ] Alert rules are loaded (Alerts page lists them).
- [ ] **Grafana dashboard has data.** An empty panel usually means no traffic yet (generate some), a dropped port-forward, or a wrong query label.
- [ ] You can explain each panel in one sentence: requests, error rate, latency, CPU, memory, replicas.

## 10. Scaling and resilience (prove it, do not assume it)
- [ ] **Load test**: replicas rise above 2 when CPU passes the target, then fall back.
- [ ] **Delete a pod**: `kubectl -n node-app delete pod <name>`. A new one appears and the site stays up.
- [ ] **Deploy a change** end to end (edit, push, wait, refresh). Time how long it takes.
- [ ] **Roll back** by reverting the Git commit.

## 11. Security scanning: read the results
- [ ] **SonarQube**: a passing gate is **not** "no issues". Open the issue list and decide: fix, or mark as reviewed with a reason.
- [ ] **Trivy**: read which library, installed version, fixed version. Decide: update the dependency, or change the base image, or (last resort) remove what you do not need.
- [ ] `npm audit` is clean for production dependencies.
- [ ] Containers run **non-root**; images contain **only what they need**.

## 12. Cost and cleanup
- [ ] You know **what bills by the hour**: EKS control plane, EC2 instances, load balancers, NAT gateways, public IPv4 addresses, EBS volumes.
- [ ] Teardown in the **right order**: delete the app (so the ALB goes) → delete the other Argo applications → uninstall Argo CD → `terraform destroy`.
- [ ] After destroy, confirm **nothing is left**:
  ```bash
  aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName'
  aws ec2 describe-instances --filters Name=instance-state-name,Values=running --query 'Reservations[].Instances[].InstanceId'
  aws ec2 describe-nat-gateways --filter Name=state,Values=available --query 'NatGateways[].NatGatewayId'
  aws ec2 describe-addresses --query 'Addresses[].PublicIp'
  aws ec2 describe-volumes --filters Name=status,Values=available --query 'Volumes[].VolumeId'
  aws eks list-clusters
  ```
- [ ] **Check the Billing page the next day.**

## 13. Documentation and portfolio
- [ ] **Screenshots** of each layer working (S3 state, EC2, EKS, green pipeline, ECR images, quality gate, Argo CD apps, Prometheus targets, Grafana dashboard, the app page).
- [ ] An **architecture diagram** and a one-paragraph "how it works".
- [ ] A **runbook** (the steps in order, each with a check) and a **problems table** (symptom, cause, fix).
- [ ] **Redact** tokens, passwords, account IDs and IPs you do not want public.
- [ ] You can answer in an interview: *Why GitOps? Why does Jenkins not deploy? What does the quality gate do? How does the autoscaler get its numbers? How do you roll back? What does this cost and how do you clean up?*

---

## Command cheat sheet

| Layer | Command | Tells you |
|---|---|---|
| AWS | `aws sts get-caller-identity` | which account and user you are |
| Terraform | `terraform plan` / `terraform output` | what will change / the values you need |
| Server | `sudo tail -f /var/log/cloud-init-output.log` | whether first boot finished |
| Server | `sudo journalctl -u jenkins -n 60` | Jenkins errors (find the Logging ID) |
| Server | `sudo docker ps` / `sudo docker logs sonarqube --tail 30` | container state and errors |
| SonarQube | `curl -s localhost:9000/api/system/status` | `UP` when ready |
| Jenkins | Console Output, first `ERROR` | why a stage failed |
| Git | `git pull --rebase` then `git log --oneline -5` | what Jenkins committed |
| Cluster | `kubectl get nodes` / `kubectl get pods -A` | cluster and pod health |
| Pods | `kubectl describe pod <p>` (Events) / `kubectl logs <p>` | why a pod is unhappy |
| Argo CD | `kubectl -n argocd get applications` | Synced and Healthy |
| Ingress | `kubectl -n kube-system logs deploy/aws-load-balancer-controller --tail=30` | why there is no ALB |
| Autoscaler | `kubectl -n <ns> get hpa -w` | CPU % and replicas live |
| Prometheus | `/targets` page | UP or DOWN per target |
