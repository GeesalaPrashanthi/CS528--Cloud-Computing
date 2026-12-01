#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"

PROJECT_ID="${PROJECT_ID:-enduring-trees-508117-p7}"
REGION="${REGION:-us-central1}"
ZONE="${ZONE:-us-central1-a}"
BUCKET="${BUCKET:-cs528-hw2-pgeesala}"
CLUSTER=hw9-cluster
REPO=hw9-repo
SERVER_SA="hw9-server-sa@$PROJECT_ID.iam.gserviceaccount.com"
IMAGE="$REGION-docker.pkg.dev/$PROJECT_ID/$REPO/hw9-server:v1"

gcloud config set project "$PROJECT_ID"

echo "Enabling APIs..."
gcloud services enable \
  container.googleapis.com \
  artifactregistry.googleapis.com \
  cloudbuild.googleapis.com \
  compute.googleapis.com \
  iam.googleapis.com \
  logging.googleapis.com \
  monitoring.googleapis.com \
  storage.googleapis.com

echo "Creating service account..."
if ! gcloud iam service-accounts describe "$SERVER_SA" >/dev/null 2>&1; then
  gcloud iam service-accounts create hw9-server-sa \
    --display-name="CS528 HW9 GKE Service Account"
fi

for ROLE in roles/container.defaultNodeServiceAccount roles/logging.logWriter
do
  gcloud projects add-iam-policy-binding "$PROJECT_ID" \
    --member="serviceAccount:$SERVER_SA" \
    --role="$ROLE" --condition=None
done

gcloud storage buckets add-iam-policy-binding "gs://$BUCKET" \
  --member="serviceAccount:$SERVER_SA" \
  --role=roles/storage.objectViewer

echo "Preparing Artifact Registry..."
if ! gcloud artifacts repositories describe "$REPO" \
  --location="$REGION" >/dev/null 2>&1; then
  gcloud artifacts repositories create "$REPO" \
    --repository-format=docker \
    --location="$REGION"
fi

gcloud artifacts repositories add-iam-policy-binding "$REPO" \
  --location="$REGION" \
  --member="serviceAccount:$SERVER_SA" \
  --role=roles/artifactregistry.reader

gcloud builds submit --tag "$IMAGE" .

echo "Creating reporter VM..."
if ! gcloud compute instances describe hw9-reporter \
  --zone="$ZONE" >/dev/null 2>&1; then
  gcloud compute instances create hw9-reporter \
    --zone="$ZONE" \
    --machine-type=e2-micro \
    --network=default \
    --image-family=debian-12 \
    --image-project=debian-cloud \
    --boot-disk-size=10GB \
    --tags=hw9-reporter \
    --no-service-account \
    --no-scopes \
    --metadata-from-file=startup-script=reporter-startup.sh
fi

REPORTER_IP=$(gcloud compute instances describe hw9-reporter \
  --zone="$ZONE" \
  --format='get(networkInterfaces[0].networkIP)')

REPORTER_URL="http://$REPORTER_IP:8081"

echo "Creating GKE cluster..."
if ! gcloud container clusters describe "$CLUSTER" \
  --zone="$ZONE" >/dev/null 2>&1; then
  gcloud container clusters create "$CLUSTER" \
    --zone="$ZONE" \
    --num-nodes=1 \
    --machine-type=e2-standard-2 \
    --disk-type=pd-standard \
    --disk-size=20 \
    --network=default \
    --enable-ip-alias \
    --service-account="$SERVER_SA" \
    --scopes=cloud-platform \
    --release-channel=regular
fi

gcloud container clusters get-credentials "$CLUSTER" \
  --zone="$ZONE" --project="$PROJECT_ID"

POD_CIDR=$(gcloud container clusters describe "$CLUSTER" \
  --zone="$ZONE" --format='get(clusterIpv4Cidr)')

if ! gcloud compute firewall-rules describe hw9-allow-reporter \
  >/dev/null 2>&1; then
  gcloud compute firewall-rules create hw9-allow-reporter \
    --network=default \
    --direction=INGRESS \
    --action=ALLOW \
    --rules=tcp:8081 \
    --source-ranges="$POD_CIDR" \
    --target-tags=hw9-reporter
fi

echo "Deploying application..."
if ! kubectl get deployment hw9-server >/dev/null 2>&1; then
  kubectl create deployment hw9-server \
    --image="$IMAGE" --port=8080 --replicas=1
else
  kubectl set image deployment/hw9-server hw9-server="$IMAGE"
fi

kubectl set env deployment/hw9-server \
  BUCKET="$BUCKET" \
  PORT=8080 \
  REPORTER_URL="$REPORTER_URL"

kubectl rollout restart deployment/hw9-server

if ! kubectl get service hw9-service >/dev/null 2>&1; then
  kubectl expose deployment hw9-server \
    --name=hw9-service \
    --type=LoadBalancer \
    --port=80 \
    --target-port=8080
fi

kubectl rollout status deployment/hw9-server --timeout=300s

echo "Deployment complete."
kubectl get nodes
kubectl get deployments
kubectl get pods
kubectl get services

echo "Check the external IP using: kubectl get service hw9-service"
