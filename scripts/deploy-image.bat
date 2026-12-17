@echo off & setlocal enabledelayedexpansion
rem Deploy the pushed image to AWS EKS with kubectl.
rem Run from the repository root with scripts\deploy-image.bat

set "APP_NAME=compile-test-container-1"
set "NAMESPACE=compile-test-container-1"

where aws >nul 2>&1
if !ERRORLEVEL! neq 0 (echo The AWS CLI is required but not installed & exit /b 1)
where kubectl >nul 2>&1
if !ERRORLEVEL! neq 0 (echo kubectl is required but not installed & exit /b 1)

echo === Deploying !APP_NAME! to AWS EKS ===
set /p AWS_REGION="Enter the AWS region (for example us-east-1) "
set /p CLUSTER_NAME="Enter the EKS cluster name "
set /p IMAGE_URI="Enter the full image URI (registry/repository and tag) "

if "!AWS_REGION!"=="" (echo Region is required & exit /b 1)
if "!CLUSTER_NAME!"=="" (echo Cluster name is required & exit /b 1)
if "!IMAGE_URI!"=="" (echo Image URI is required & exit /b 1)

set /p SMTP_HOST="Enter value for AppSettings__SmtpHost (or press Enter to skip) "
set /p SMTP_PORT="Enter value for AppSettings__SmtpPort (or press Enter to skip, default 587) "
if "!SMTP_PORT!"=="" set "SMTP_PORT=587"
set /p EMAIL_FROM="Enter value for AppSettings__EmailFrom (or press Enter to skip, default info@dotnet-signup-verification-api.com) "
if "!EMAIL_FROM!"=="" set "EMAIL_FROM=info@dotnet-signup-verification-api.com"

rem credentials are read without echo through PowerShell and passed through a temporary file
set "JWT_SECRET="
set "SMTP_USER="
set "SMTP_PASS="
call :readsecret "Enter value for AppSettings__Secret (JWT signing secret, required)"
set /p JWT_SECRET=<"%TEMP%\eks_secret.txt"
del "%TEMP%\eks_secret.txt" >nul 2>&1
if "!JWT_SECRET!"=="" (echo AppSettings__Secret is required & exit /b 1)
call :readsecret "Enter value for AppSettings__SmtpUser (or press Enter to skip)"
set /p SMTP_USER=<"%TEMP%\eks_secret.txt"
del "%TEMP%\eks_secret.txt" >nul 2>&1
call :readsecret "Enter value for AppSettings__SmtpPass (or press Enter to skip)"
set /p SMTP_PASS=<"%TEMP%\eks_secret.txt"
del "%TEMP%\eks_secret.txt" >nul 2>&1

echo Configuring kubectl for cluster !CLUSTER_NAME! ...
aws eks update-kubeconfig --region !AWS_REGION! --name !CLUSTER_NAME!
if !ERRORLEVEL! neq 0 (echo Could not configure kubectl for the EKS cluster & exit /b 1)
kubectl cluster-info
if !ERRORLEVEL! neq 0 (echo kubectl cannot reach the cluster & exit /b 1)

echo Creating the namespace ...
kubectl apply -f kubernetes\namespace.yaml
if !ERRORLEVEL! neq 0 (echo Namespace apply failed & exit /b 1)

echo Creating the Secret !APP_NAME!-secrets ...
kubectl create secret generic !APP_NAME!-secrets -n !NAMESPACE! "--from-literal=AppSettings__Secret=!JWT_SECRET!" "--from-literal=AppSettings__SmtpUser=!SMTP_USER!" "--from-literal=AppSettings__SmtpPass=!SMTP_PASS!" --dry-run=client -o yaml | kubectl apply -f -
if !ERRORLEVEL! neq 0 (echo Secret creation failed & exit /b 1)

rem fill the placeholders in a copy of the manifest, the original stays untouched
copy /y kubernetes\deployment.yaml "%TEMP%\deployment.rendered.yaml" >nul
powershell -NoProfile -Command "$f=Join-Path $env:TEMP 'deployment.rendered.yaml'; $c=Get-Content -Raw $f; $c=$c.Replace('{{IMAGE_URI}}',$env:IMAGE_URI).Replace('{{NAMESPACE}}',$env:NAMESPACE).Replace('{{AppSettings__SmtpHost}}',$env:SMTP_HOST).Replace('{{AppSettings__SmtpPort}}',$env:SMTP_PORT).Replace('{{AppSettings__EmailFrom}}',$env:EMAIL_FROM); Set-Content -Path $f -Value $c -NoNewline"
if !ERRORLEVEL! neq 0 (echo Placeholder replacement failed & exit /b 1)

echo Applying the manifests ...
kubectl apply -f "%TEMP%\deployment.rendered.yaml"
if !ERRORLEVEL! neq 0 (
    echo Deployment apply failed
    echo Rollback with kubectl rollout undo deployment/!APP_NAME! -n !NAMESPACE!
    del "%TEMP%\deployment.rendered.yaml" >nul 2>&1
    exit /b 1
)
del "%TEMP%\deployment.rendered.yaml" >nul 2>&1
kubectl apply -f kubernetes\service.yaml
if !ERRORLEVEL! neq 0 (echo Service apply failed & exit /b 1)
kubectl apply -f kubernetes\ingress.yaml
if !ERRORLEVEL! neq 0 (echo Ingress apply failed - is the AWS Load Balancer Controller installed & exit /b 1)

echo Waiting for the rollout ...
kubectl rollout status deployment/!APP_NAME! -n !NAMESPACE! --timeout=300s
if !ERRORLEVEL! neq 0 (
    echo Rollout failed
    echo Rollback with kubectl rollout undo deployment/!APP_NAME! -n !NAMESPACE!
    echo Inspect with kubectl describe pods -n !NAMESPACE!
    exit /b 1
)

kubectl get pods,svc,ingress -n !NAMESPACE!
echo The application URL is the ADDRESS of the ingress above, use the host header !APP_NAME!.example.com
echo Deployment finished.
endlocal
exit /b 0

:readsecret
powershell -NoProfile -Command "$s=Read-Host '%~1' -AsSecureString; $p=(New-Object System.Net.NetworkCredential('',$s)).Password; Set-Content -Path (Join-Path $env:TEMP 'eks_secret.txt') -Value $p -NoNewline"
exit /b 0
