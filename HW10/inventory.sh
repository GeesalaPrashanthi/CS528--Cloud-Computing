#!/usr/bin/env bash
set -euo pipefail
: "${PROJECT:?Set PROJECT}"
for resources in instances disks addresses forwarding-rules backend-services health-checks instance-groups networks subnets firewall-rules; do
  printf '\n%s\n' "$resources"
  if [[ $resources == subnets ]]; then
    gcloud compute networks subnets list --project "$PROJECT" --filter='name~^hw10-'
  else
    gcloud compute "$resources" list --project "$PROJECT" --filter='name~^hw10-'
  fi
done
gcloud sql instances list --project "$PROJECT" --filter='name~^hw10-'
gcloud iam service-accounts list --project "$PROJECT" --filter='email~^hw10-'
gcloud secrets list --project "$PROJECT" --filter='name~hw10-'
gcloud pubsub topics list --project "$PROJECT" --filter='name~hw10-'
gcloud pubsub subscriptions list --project "$PROJECT" --filter='name~hw10-'
gcloud storage buckets list --project "$PROJECT" --filter='name~-hw10-'
