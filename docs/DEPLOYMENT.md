# Deployment Guide: compile_test_container_1 on AWS EKS

ASP.NET Core 6.0 Web API (`WebApi.csproj`, sign-up and verification API with JWT, SQLite and EF Core, MailKit). Image and Kubernetes objects are named `compile-test-container-1`.

## 1. Prerequisites and system requirements

- Docker 20.10 or later (builds the image; Linux containers).
- AWS CLI v2, configured with `aws configure` or SSO.
- kubectl matching the cluster's minor version.
- eksctl (to create a cluster) and an IAM identity that may use ECR (`ecr:*` on the repository, `ecr:GetAuthorizationToken`), `eks:DescribeCluster`, and is mapped into the cluster (access entry or `aws-auth`).
- On the cluster: the AWS Load Balancer Controller (for the ALB Ingress).
- .NET 6 SDK only when building outside Docker (the Docker build brings its own SDK).
- Resources per pod: request 250m CPU / 512Mi memory, limit 500m CPU / 1Gi memory.

## 2. Local setup with Docker Compose

Compose runs only the application. Credentials are taken from the shell that runs compose; none is written in a file.

```bash
export AppSettings__Secret='<a long random string used to sign JWTs>'
export AppSettings__SmtpUser='<smtp user>'
export AppSettings__SmtpPass='<smtp password>'
export AppSettings__SmtpHost='smtp.example.com'   # optional
docker compose up --build
curl http://localhost:8080/health
```

The API is on `http://localhost:8080` (Swagger at `/swagger`). The SQLite database lives in the `app-data` volume at `/data/WebApiDatabase.db`; the migrations run at start-up. `app-logs` is mounted at `/app/logs` and `appsettings.json` is mounted read-only.

## 3. Build and push

Run both scripts from the repository root.

- Linux/macOS: `./scripts/build-push.sh`
- Windows: `scripts\build-push.bat`

They ask for the registry (1. AWS ECR, 2. Docker Hub), its details, then the image tag (empty means `latest`), build `docker build -f Dockerfile -t <registry>/<repo>:<tag> .`, log in and push. For ECR the login is `aws ecr get-login-password --region $AWS_REGION | docker login --username AWS --password-stdin $REGISTRY_URL`, and the repository is created if missing.

## 4. The image

- Build stage: `mcr.microsoft.com/dotnet/sdk:6.0`; the `.csproj` is copied first and restored, then one `dotnet publish -c Release -r linux-x64 --self-contained true -o /app/publish`.
- Runtime stage: `mcr.microsoft.com/dotnet/runtime:6.0`. This image does not hold the ASP.NET Core shared framework, so the application is published **self-contained** for linux-x64 and started through its executable `./WebApi`.
- Non-root user (UID 10001), `ASPNETCORE_URLS=http://+:8080`, `ASPNETCORE_ENVIRONMENT=Production`, exec-form entry point so SIGTERM reaches the application (graceful shutdown). No HEALTHCHECK instruction: Kubernetes probes `/health`.
- The application listens on port 8080 (it was `http://localhost:4000` hard-coded in `Program.cs`; it now reads `ASPNETCORE_URLS`). Without that variable, outside a container, Kestrel uses its default `http://localhost:5000`.

## 5. Health check endpoint

The application had none, so `Program.cs` now has `services.AddHealthChecks()` and `app.MapHealthChecks("/health")`. It answers `200 Healthy` from start-up for as long as the process runs, on port 8080. Liveness and readiness probes use `GET /health` on 8080. The application's own work does not end after start-up: it is a web server.

## 6. AWS EKS cluster setup and kubectl

```bash
eksctl create cluster --name my-cluster --region us-east-1 --nodes 2
aws eks update-kubeconfig --region us-east-1 --name my-cluster
kubectl cluster-info
```

Install the AWS Load Balancer Controller (Helm chart `eks/aws-load-balancer-controller`) with its IAM policy and service account. Allow the node role to pull from ECR (the managed policy `AmazonEC2ContainerRegistryReadOnly`).

## 7. Deploying

`./scripts/deploy-image.sh` (or `scripts\deploy-image.bat`) asks for the region, cluster name, image URI (full registry path with tag), the values of the environment variables and the credentials (hidden input). It then configures kubectl (`aws eks update-kubeconfig`), checks `kubectl cluster-info`, applies `namespace.yaml`, creates the Secret `compile-test-container-1-secrets`, fills the placeholders, applies `deployment.yaml`, `service.yaml`, `ingress.yaml`, waits with `kubectl rollout status deployment/compile-test-container-1 -n compile-test-container-1` and prints pods, service, ingress and the URL.

Manifests (`kubernetes/`):

- `namespace.yaml`: namespace `compile-test-container-1`.
- `deployment.yaml`: 2 replicas; one container with `image: "{{IMAGE_URI}}"`, port 8080, resources (250m/512Mi requests, 500m/1Gi limits), liveness and readiness probes on `/health`, an `emptyDir` volume at `/data` for the SQLite file, env from placeholders (`{{AppSettings__SmtpHost}}`, `{{AppSettings__SmtpPort}}`, `{{AppSettings__EmailFrom}}`) and from the Secret (`AppSettings__Secret`, `AppSettings__SmtpUser`, `AppSettings__SmtpPass`).
- `service.yaml`: ClusterIP `compile-test-container-1-service`, port 80 to 8080.
- `ingress.yaml`: ALB (`kubernetes.io/ingress.class: alb`, `alb.ingress.kubernetes.io/scheme: internet-facing`) for host `compile-test-container-1.example.com`, path `/`, to the service on port 80. Change the host to your domain.

Rollback: `kubectl rollout undo deployment/compile-test-container-1 -n compile-test-container-1`.

## 8. Configuration and environment variables

| Variable | Purpose | Source |
|---|---|---|
| `ASPNETCORE_URLS` | listen address, `http://+:8080` | Dockerfile / manifest |
| `ASPNETCORE_ENVIRONMENT` | `Production` | Dockerfile / manifest |
| `ConnectionStrings__WebApiDatabase` | SQLite file, `Data Source=/data/WebApiDatabase.db` | Dockerfile / manifest |
| `AppSettings__Secret` | JWT signing secret (required) | Secret |
| `AppSettings__SmtpUser`, `AppSettings__SmtpPass` | SMTP credentials | Secret |
| `AppSettings__SmtpHost`, `AppSettings__SmtpPort`, `AppSettings__EmailFrom` | e-mail settings | placeholders / compose |

`appsettings.json` no longer holds the JWT secret (it is empty); `AppSettings__Secret` sets it. The application will not issue tokens without it.

**SQLite note:** the database is a local file. In Kubernetes it sits on an `emptyDir`, so each replica has its own database and data is lost when a pod is replaced. For shared or durable data move to a managed database (code change, not done here) or use a single replica with a PersistentVolumeClaim (EBS CSI driver).

## 9. Security considerations

- Non-root user (10001); no package manager or tools in the runtime stage.
- Credentials only in the Kubernetes Secret; for stronger protection use AWS Secrets Manager with the Secrets Store CSI driver and enable EKS secret encryption with KMS.
- HTTPS: TLS terminates at the ALB (add `alb.ingress.kubernetes.io/certificate-arn` and `listen-ports`); the pod listens on plain HTTP. Add HSTS and security headers at the ALB or in middleware.
- The CORS policy in code allows every origin with credentials; restrict it before production. Swagger is exposed in every environment.
- Several NuGet packages (AutoMapper 11.0.1, MailKit 3.1.1, System.IdentityModel.Tokens.Jwt 6.16.0) have known vulnerabilities, and .NET 6 is out of support; plan an upgrade.
- Data protection keys are not persisted; the application uses its own JWT, not cookie authentication.

## 10. .NET runtime notes and tuning

- Kestrel: port from `ASPNETCORE_URLS`; WebSockets and limits through the `Kestrel` configuration section.
- Garbage collector: workstation GC, `DOTNET_GCHeapHardLimitPercent=75` so the heap stays inside the container limit; set `DOTNET_gcServer=1` only with more CPU.
- Invariant globalization (`DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1`) and `TZ=UTC`: the runtime image has no ICU libraries.
- Monitoring: Application Insights or OpenTelemetry can be added later; use CloudWatch Container Insights for pod metrics and logs (console logging is on).

## 11. Troubleshooting

- Pod failures: `kubectl get pods -n compile-test-container-1`, `kubectl describe pod <pod> -n compile-test-container-1`, `kubectl logs <pod> -n compile-test-container-1`. `ImagePullBackOff` means the ECR URI or node permissions are wrong; `CrashLoopBackOff` often means a write error to `/data` or a missing Secret key; readiness failing means `/health` is not answering on 8080.
- Service issues: `kubectl get endpoints -n compile-test-container-1`; empty endpoints mean the selector `app: compile-test-container-1` or the readiness probe fails. Test with `kubectl port-forward svc/compile-test-container-1-service 8080:80 -n compile-test-container-1`.
- Ingress problems: `kubectl describe ingress compile-test-container-1-ingress -n compile-test-container-1`; check the AWS Load Balancer Controller logs (`kubectl logs -n kube-system deployment/aws-load-balancer-controller`), subnet tags (`kubernetes.io/role/elb=1`) and that the ALB target group is healthy on `/health`.
- EKS: `aws eks describe-cluster`, check IAM mapping when kubectl returns `Unauthorized`.

## 12. Scaling and management

- Manual: `kubectl scale deployment/compile-test-container-1 --replicas=4 -n compile-test-container-1` (see the SQLite note first: replicas do not share data).
- HPA: `kubectl autoscale deployment compile-test-container-1 --cpu-percent=70 --min=2 --max=6 -n compile-test-container-1` (needs metrics-server).
- Rolling updates: deploy a new image tag with `kubectl set image deployment/compile-test-container-1 compile-test-container-1=<new image> -n compile-test-container-1`, watch with `kubectl rollout status`, history with `kubectl rollout history`, roll back with `kubectl rollout undo`.
- Nodes: `eksctl scale nodegroup` or Cluster Autoscaler / Karpenter.
