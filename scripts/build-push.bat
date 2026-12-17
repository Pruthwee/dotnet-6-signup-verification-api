@echo off & setlocal enabledelayedexpansion
rem Build the application image and push it to AWS ECR or Docker Hub.
rem Run from the repository root with scripts\build-push.bat

set "PROJECT_NAME=compile_test_container_1"
set "IMAGE_NAME=compile-test-container-1"

echo === Build and push for !IMAGE_NAME! ===
echo Select the registry
echo   1. AWS ECR
echo   2. Docker Hub
set /p REGISTRY_CHOICE="Enter 1 or 2 "

if "!REGISTRY_CHOICE!"=="1" (
    set /p AWS_REGION="Enter the AWS region (for example us-east-1) "
    set /p AWS_ACCOUNT_ID="Enter the AWS account ID "
    set /p ECR_REPO="Enter the ECR repository name (Enter for !IMAGE_NAME!) "
    if "!ECR_REPO!"=="" set "ECR_REPO=!IMAGE_NAME!"
) else if "!REGISTRY_CHOICE!"=="2" (
    set /p DOCKER_USERNAME="Enter the Docker Hub username "
    set /p DOCKER_PASSWORD="Enter the Docker Hub password or access token "
    set /p DOCKER_REPO="Enter the repository name (Enter for !IMAGE_NAME!) "
    if "!DOCKER_REPO!"=="" set "DOCKER_REPO=!IMAGE_NAME!"
) else (
    echo Invalid choice
    exit /b 1
)

set /p IMAGE_TAG="Enter the image tag (Enter for latest) "
if "!IMAGE_TAG!"=="" set "IMAGE_TAG=latest"
rem sanitize the tag with PowerShell string manipulation
set "RAW_TAG=!IMAGE_TAG!"
powershell -NoProfile -Command "$t=$env:RAW_TAG.ToLower() -replace '[^a-z0-9._-]+','-'; $t=$t.Trim('-'); if ($t -eq '') { $t='latest' }; Set-Content -Path $env:TEMP\image_tag.txt -Value $t -NoNewline"
if !ERRORLEVEL! neq 0 (echo Tag sanitizing failed & exit /b 1)
set /p IMAGE_TAG=<"%TEMP%\image_tag.txt"
del "%TEMP%\image_tag.txt" >nul 2>&1

if "!REGISTRY_CHOICE!"=="1" (
    set "REGISTRY_URL=!AWS_ACCOUNT_ID!.dkr.ecr.!AWS_REGION!.amazonaws.com"
    set "FULL_IMAGE_NAME=!REGISTRY_URL!/!ECR_REPO!:!IMAGE_TAG!"
) else (
    set "FULL_IMAGE_NAME=!DOCKER_USERNAME!/!DOCKER_REPO!:!IMAGE_TAG!"
)

echo Building image !FULL_IMAGE_NAME! ...
docker build -f Dockerfile -t !FULL_IMAGE_NAME! .
if !ERRORLEVEL! neq 0 (echo Docker build failed & exit /b 1)

if "!REGISTRY_CHOICE!"=="1" (
    echo Logging in to AWS ECR ...
    aws ecr get-login-password --region !AWS_REGION! | docker login --username AWS --password-stdin !REGISTRY_URL!
    if !ERRORLEVEL! neq 0 (echo ECR login failed & exit /b 1)
    aws ecr describe-repositories --repository-names !ECR_REPO! --region !AWS_REGION! >nul 2>&1
    if !ERRORLEVEL! neq 0 (echo Creating ECR repository... & aws ecr create-repository --repository-name !ECR_REPO! --region !AWS_REGION!)
) else (
    echo Logging in to Docker Hub ...
    echo !DOCKER_PASSWORD! | docker login --username !DOCKER_USERNAME! --password-stdin
    if !ERRORLEVEL! neq 0 (echo Docker Hub login failed & exit /b 1)
)

echo Pushing !FULL_IMAGE_NAME! ...
docker push !FULL_IMAGE_NAME!
if !ERRORLEVEL! neq 0 (echo Docker push failed & exit /b 1)

echo Done. Image pushed to !FULL_IMAGE_NAME!
echo Use this image URI with scripts\deploy-image.bat
endlocal
