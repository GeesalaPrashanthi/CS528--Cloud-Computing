# CS528 Cloud Computing – Homework 9

## Overview

This assignment extends Homework 4 by containerizing
the Python web server and deploying it on Google
Kubernetes Engine (GKE).

## Architecture

- Google Kubernetes Engine: containerized web server
- Artifact Registry: Docker image storage
- Cloud Build: container image build
- Cloud Storage: existing HTML files
- Cloud Logging: HTTP request and error logging
- Compute Engine: HTTP client and banned-country reporter
- External LoadBalancer: public web server endpoint

## Files

- server.py: HTTP web server
- reporter.py: banned-country monitoring application
- reporter-startup.sh: reporter VM startup configuration
- Dockerfile: container image configuration
- requirements.txt: Python dependencies
- deploy-hw9.sh: automated GKE deployment
- http-client: provided HTTP testing utility

## Deployment

Authenticate with Google Cloud and run:

    chmod +x deploy-hw9.sh
    ./deploy-hw9.sh

The script configures IAM permissions, builds the
container image, creates the reporter VM and GKE
cluster, deploys the application, and exposes it
through an external load balancer.

No manually created Kubernetes YAML files are required.

## Verification

    kubectl get nodes
    kubectl get deployments
    kubectl get pods
    kubectl get services

Retrieve the external IP:

    export SERVER_IP=$(kubectl get service hw9-service \
      -o jsonpath='{.status.loadBalancer.ingress[0].ip}')

## HTTP Testing

Successful request:

    curl -i "http://$SERVER_IP/0.html"

Missing file:

    curl -i "http://$SERVER_IP/nonexistent.html"

Unsupported HTTP method:

    curl -i -X PUT "http://$SERVER_IP/0.html"

Forbidden country:

    curl -i "http://$SERVER_IP/1.html" \
      -H "X-Country: Iran"

## Results

- GET and POST: HTTP 200
- Missing files: HTTP 404
- PUT, DELETE, HEAD, CONNECT, OPTIONS, TRACE, PATCH: HTTP 501
- Simulated banned-country requests: HTTP 403
- Forbidden requests successfully delivered to reporter VM
- HTTP 404 and 501 responses verified in Cloud Logging
- Bulk HTTP client executed from a Compute Engine VM
- Browser demonstrations completed successfully

Country information is simulated using the X-Country header.

## Cleanup

After testing, the GKE cluster, Compute Engine VMs,
load balancer, HW9 Artifact Registry repository,
firewall rule and dedicated service account were deleted.

The original Cloud Storage dataset was preserved.
