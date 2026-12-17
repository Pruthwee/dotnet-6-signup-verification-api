#!/bin/bash
# Deploy the pushed image to AWS EKS with kubectl.
# Run from the repository root: ./scripts/deploy-image.sh
set -e
set -o pipefail

APP_NAME="compile-test-container-1"
NAMESPACE="$APP_NAME"

for tool in aws kubectl sed; do
  command -v "$tool" >/dev/null 2>&1 || { echo "Error: $tool is required but not installed."; exit 1; }
done

echo "=== Deploying $APP_NAME to AWS EKS ==="
read -r -p "Enter the AWS region (for example us-east-1): " AWS_REGION
read -r -p "Enter the EKS cluster name: " CLUSTER_NAME
read -r -p "Enter the full image URI (registry/repository:tag): " IMAGE_URI

if [ -z "$AWS_REGION" ] || [ -z "$CLUSTER_NAME" ] || [ -z "$IMAGE_URI" ]; then
  echo "Error: region, cluster name and image URI are required."
  exit 1
fi

# Environment variables of the application
read -r -p "Enter value for AppSettings__SmtpHost (or press Enter to skip): " SMTP_HOST
read -r -p "Enter value for AppSettings__SmtpPort (or press Enter to skip, default 587): " SMTP_PORT
SMTP_PORT=${SMTP_PORT:-587}
read -r -p "Enter value for AppSettings__EmailFrom (or press Enter to skip, default info@dotnet-signup-verification-api.com): " EMAIL_FROM
EMAIL_FROM=${EMAIL_FROM:-info@dotnet-signup-verification-api.com}

# Credentials, not echoed
read -r -s -p "Enter value for AppSettings__Secret (JWT signing secret, required): " JWT_SECRET
echo
if [ -z "$JWT_SECRET" ]; then
  echo "Error: AppSettings__Secret is required."
  exit 1
fi
read -r -s -p "Enter value for AppSettings__SmtpUser (or press Enter to skip): " SMTP_USER
echo
read -r -s -p "Enter value for AppSettings__SmtpPass (or press Enter to skip): " SMTP_PASS
echo

# escape characters that are special in a sed replacement (with | as delimiter)
esc() { printf '%s' "$1" | sed -e 's/[\\&|]/\\&/g'; }

echo "Configuring kubectl for cluster $CLUSTER_NAME ..."
aws eks update-kubeconfig --region "$AWS_REGION" --name "$CLUSTER_NAME" || { echo "Error: could not configure kubectl for the EKS cluster."; exit 1; }
kubectl cluster-info || exit 1

echo "Creating the namespace ..."
kubectl apply -f kubernetes/namespace.yaml || { echo "Error: namespace apply failed."; exit 1; }

echo "Creating the Secret $APP_NAME-secrets ..."
kubectl create secret generic "$APP_NAME-secrets" -n "$NAMESPACE" \
  --from-literal=AppSettings__Secret="$JWT_SECRET" \
  --from-literal=AppSettings__SmtpUser="$SMTP_USER" \
  --from-literal=AppSettings__SmtpPass="$SMTP_PASS" \
  --dry-run=client -o yaml | kubectl apply -f - || { echo "Error: secret creation failed."; exit 1; }

# fill the placeholders (a backup of the manifest is restored at the end)
cp kubernetes/deployment.yaml kubernetes/deployment.yaml.orig
restore() { mv -f kubernetes/deployment.yaml.orig kubernetes/deployment.yaml 2>/dev/null || true; }
trap restore EXIT

sed -i.bak "s|{{IMAGE_URI}}|$(esc "$IMAGE_URI")|g" kubernetes/deployment.yaml
sed -i.bak "s|{{NAMESPACE}}|$(esc "$NAMESPACE")|g" kubernetes/deployment.yaml
sed -i.bak "s|{{AppSettings__SmtpHost}}|$(esc "$SMTP_HOST")|g" kubernetes/deployment.yaml
sed -i.bak "s|{{AppSettings__SmtpPort}}|$(esc "$SMTP_PORT")|g" kubernetes/deployment.yaml
sed -i.bak "s|{{AppSettings__EmailFrom}}|$(esc "$EMAIL_FROM")|g" kubernetes/deployment.yaml
rm -f kubernetes/deployment.yaml.bak

echo "Applying the manifests ..."
kubectl apply -f kubernetes/deployment.yaml || { echo "Error: deployment apply failed."; echo "Rollback: kubectl rollout undo deployment/$APP_NAME -n $NAMESPACE"; exit 1; }
kubectl apply -f kubernetes/service.yaml || { echo "Error: service apply failed."; exit 1; }
kubectl apply -f kubernetes/ingress.yaml || { echo "Error: ingress apply failed (is the AWS Load Balancer Controller installed?)."; exit 1; }

echo "Waiting for the rollout ..."
if ! kubectl rollout status deployment/"$APP_NAME" -n "$NAMESPACE" --timeout=300s; then
  echo "Error: rollout failed."
  echo "Rollback with: kubectl rollout undo deployment/$APP_NAME -n $NAMESPACE"
  echo "Inspect with: kubectl describe pods -n $NAMESPACE ; kubectl logs deployment/$APP_NAME -n $NAMESPACE"
  exit 1
fi

kubectl get pods,svc,ingress -n "$NAMESPACE"

INGRESS_HOST=$(kubectl get ingress "$APP_NAME-ingress" -n "$NAMESPACE" -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)
if [ -n "$INGRESS_HOST" ]; then
  echo "Application URL: http://$INGRESS_HOST (Host header $APP_NAME.example.com)"
else
  echo "The ALB address is not ready yet. Check later with: kubectl get ingress -n $NAMESPACE"
fi
echo "Deployment finished."
