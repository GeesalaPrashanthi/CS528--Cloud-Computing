# CS 528 Homework 10

Terraform provisions an isolated network, two web VMs in separate zones, an external
passthrough TCP load balancer, a temporary MySQL instance, GCS buckets, and a Pub/Sub
listener VM. The listener VM doubles as the host for the instructor-supplied Linux
client copied from HW5. The web server uses HW5-compatible request and error tables
and returns the HW8 `X-Server-Zone` header. A separate GCS bucket is available for
temporary evidence. Keep the submission evidence locally before destruction.

## Deploy

Run these commands from this directory in Bash. Use a billing-enabled project with
permissions to create these resources and manage the listed IAM bindings. The account
also needs SSH access to the VMs through IAP (including IAP Tunnel Resource Accessor).

```bash
set -o pipefail
cp terraform.tfvars.example terraform.tfvars
# Edit project_id. Keep existing_bucket for the original HW2 dataset.
gcloud auth login
gcloud auth application-default login
export PROJECT=YOUR_PROJECT_ID REGION=us-central1
gcloud config set project "$PROJECT"
gcloud auth application-default set-quota-project "$PROJECT"

mkdir -p evidence
terraform init
terraform fmt
terraform validate
terraform plan -out=hw10.tfplan
terraform apply hw10.tfplan | tee evidence/apply.txt
export IP=$(terraform output -raw load_balancer_ip)
export BASE="http://$IP:8080"
export BUCKET=$(terraform output -raw pages_bucket)
export CLIENT_ZONE="$REGION-a"
export CLIENT=hw10-listener
terraform state list | tee evidence/state-before-cleanup.txt
```

With `existing_bucket` populated, Terraform grants the HW10 web identity read
access to that bucket. The existing bucket and objects stay outside HW10 state.
If the HW2 bucket is unavailable, set `existing_bucket = ""` to use Terraform's
sample pages. The supplied client can randomly select indices outside the small
sample dataset, so prefer the HW2 bucket for the client demonstration.

VMs install versioned direct Python dependencies and Cloud SQL Auth Proxy v2.14.1.
systemd starts the web and listener services and retries service startup during
IAM propagation. The database password reaches the web service from Secret Manager.
Local Terraform state and saved plans contain sensitive data. Keep them private.

## Verify readiness and save creation screenshots

```bash
gcloud compute backend-services get-health hw10-web --project "$PROJECT" --region "$REGION" \
  | tee evidence/health-before.txt
gcloud compute ssh "$CLIENT" --project "$PROJECT" --zone "$CLIENT_ZONE" --tunnel-through-iap \
  --command='sudo systemctl is-active hw10-listener'
```

Wait for **two HEALTHY backends**. If startup takes longer than expected, check
`sudo journalctl -u google-startup-scripts.service -u hw10-web -u hw10-sql-proxy -u hw10-listener --no-pager -n 100`
on the relevant VM. Capture console screenshots of VM zones, backend health, SQL,
GCS and Pub/Sub while the resources exist.

## Run the supplied client and controlled probes

```bash
gcloud compute scp ./http-client "$CLIENT:~/http-client" --project "$PROJECT" \
  --zone "$CLIENT_ZONE" --tunnel-through-iap
gcloud compute ssh "$CLIENT" --project "$PROJECT" --zone "$CLIENT_ZONE" --tunnel-through-iap \
  --command="chmod +x ~/http-client && ~/http-client -d $IP -p 8080 -b $BUCKET -w pages -n 15 -i 12000 -t 5 -v" \
  | tee evidence/client.txt

{
  headers=(-H 'X-Gender: Female' -H 'X-Age: 25' -H 'X-Income: 50000' -H 'X-Time: 12:30' -H 'X-Country: USA')
  curl -si "${headers[@]}" "$BASE/1.html"
  curl -si "${headers[@]}" "$BASE/" -H 'Content-Type: application/json' -d '{"file":"1.html"}'
  curl -si "${headers[@]}" "$BASE/hw10-missing-29845.html"
  for method in PUT DELETE CONNECT OPTIONS TRACE PATCH; do
    curl -si "${headers[@]}" -X "$method" "$BASE/1.html"
  done
  curl -sI "${headers[@]}" "$BASE/1.html"
  curl -si "$BASE/1.html" -H 'X-Country: Iran'
} | tee evidence/curl.txt

gcloud logging read "logName=\"projects/$PROJECT/logs/hw10-server\"" \
  --project "$PROJECT" --freshness=1h --limit=100 --format=json > evidence/cloud-logs.json
gcloud compute ssh "$CLIENT" --project "$PROJECT" --zone "$CLIENT_ZONE" --tunnel-through-iap \
  --command='sudo journalctl -u hw10-listener --no-pager' | tee evidence/listener.txt
```

Use the following command to export both tables. The web service's systemd
environment supplies the application configuration and the Secret Manager resource
name.

```bash
gcloud compute ssh "hw10-web-$REGION-b" --project "$PROJECT" --zone "$REGION-b" \
  --tunnel-through-iap \
  --command='sudo systemctl show hw10-web -p Environment --value | xargs -x sh -c '\''sudo env "$@" /opt/hw10/venv/bin/python /opt/hw10/server.py dump'\'' sh' \
  | tee evidence/database-after-client-and-curl.txt
```

Compare actual output against the expected GET and POST 200, missing file 404
(WARNING), unsupported method 501 (ERROR), and blocked country 400 (CRITICAL plus
a Pub/Sub listener entry). The country value is supplied by the client for the
exercise. The TCP load balancer preserves the source IP used in SQL. Confirm both
tables are present, only non-200s appear in `request_errors`, and `/healthz` is absent.

## Measure failover

```bash
./failover.sh
```

The script first verifies that both zones served successful requests, then stops
zone A and sends fresh connections for 75 seconds. Report elapsed time from
issuing the stop command to the first response in the final uninterrupted
survivor-only streak, alongside the exit codes, HTTP errors, timeouts, and backend
health. Compare the observed result with the 60-second target. Export both SQL
tables again if including the failover traffic in the report.

## Cleanup and submission

Save the outputs and console screenshots first. Review the destroy plan from this
HW10 directory. If it lists precisely the intended resources, apply it via
`terraform destroy` and save the output.

```bash
terraform plan -destroy
terraform destroy | tee evidence/destroy.txt
terraform state list | tee evidence/state-after-cleanup.txt
./inventory.sh | tee evidence/inventory-after-cleanup.txt
```

Run the same inventory before cleanup for comparison. After cleanup, confirm the
inventory has no HW10 entries and the prior HW2 bucket is still present if
reused. Terraform keeps project APIs enabled because other assignments can use
them. No prior SQL instance is used. Capture corresponding console views after
cleanup.

Add this directory to the course repo and verify teaching staff can read the
GitHub link. In the PDF, include the link, deployment steps, client and status
tests, logs and Pub/Sub evidence, both SQL tables, both zones before failover,
time and error counts after stopping a backend, and before/after cleanup evidence.
Use the measured outputs from your run.
