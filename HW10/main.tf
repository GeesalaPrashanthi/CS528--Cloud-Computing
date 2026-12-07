terraform {
  required_version = ">= 1.6, < 2.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

variable "project_id" { type = string }
variable "region" {
  type    = string
  default = "us-central1"
}
variable "existing_bucket" {
  type    = string
  default = ""
}

provider "google" {
  project = var.project_id
  region  = var.region
}

locals {
  zones  = toset(["${var.region}-a", "${var.region}-b"])
  bucket = var.existing_bucket == "" ? google_storage_bucket.hw10["pages"].name : var.existing_bucket
  apis = toset([
    "compute.googleapis.com", "iam.googleapis.com", "logging.googleapis.com",
    "pubsub.googleapis.com", "secretmanager.googleapis.com", "sqladmin.googleapis.com",
    "storage.googleapis.com", "iap.googleapis.com",
  ])
}

resource "google_project_service" "api" {
  for_each           = local.apis
  service            = each.key
  disable_on_destroy = false
}

resource "random_id" "suffix" { byte_length = 4 }
resource "random_password" "db" {
  length  = 32
  special = false
}

resource "google_storage_bucket" "hw10" {
  for_each                    = toset(["pages", "evidence"])
  name                        = "${var.project_id}-hw10-${each.key}-${random_id.suffix.hex}"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = each.key == "evidence"
  soft_delete_policy {
    retention_duration_seconds = 0
  }
  depends_on = [google_project_service.api]
}

resource "google_storage_bucket_object" "sample" {
  for_each     = toset([for n in range(0, 20) : tostring(n)])
  bucket       = google_storage_bucket.hw10["pages"].name
  name         = "pages/${each.key}.html"
  content      = "<html><body>CS528 HW10 page ${each.key}</body></html>"
  content_type = "text/html"
}

resource "google_service_account" "vm" {
  for_each     = toset(["web", "listener"])
  account_id   = "hw10-${each.key}"
  display_name = "HW10 ${each.key}"
  depends_on   = [google_project_service.api]
}

resource "google_project_iam_member" "web" {
  for_each = toset(["roles/logging.logWriter", "roles/cloudsql.client"])
  role     = each.key
  project  = var.project_id
  member   = google_service_account.vm["web"].member
}

resource "google_storage_bucket_iam_member" "read_pages" {
  bucket = local.bucket
  role   = "roles/storage.objectViewer"
  member = google_service_account.vm["web"].member
}

resource "google_pubsub_topic" "forbidden" {
  name       = "hw10-forbidden"
  depends_on = [google_project_service.api]
}

resource "google_pubsub_subscription" "listener" {
  name  = "hw10-listener"
  topic = google_pubsub_topic.forbidden.id
}

resource "google_pubsub_topic_iam_member" "publisher" {
  topic  = google_pubsub_topic.forbidden.name
  role   = "roles/pubsub.publisher"
  member = google_service_account.vm["web"].member
}

resource "google_pubsub_subscription_iam_member" "subscriber" {
  subscription = google_pubsub_subscription.listener.name
  role         = "roles/pubsub.subscriber"
  member       = google_service_account.vm["listener"].member
}

resource "google_sql_database_instance" "hw10" {
  name                = "hw10-mysql-${random_id.suffix.hex}"
  region              = var.region
  database_version    = "MYSQL_8_0"
  deletion_protection = false
  settings {
    tier                        = "db-f1-micro"
    edition                     = "ENTERPRISE"
    deletion_protection_enabled = false
    ip_configuration {
      ipv4_enabled = true
    }
  }
  depends_on = [google_project_service.api]
}

resource "google_sql_database" "hw10" {
  name     = "cs528_hw10"
  instance = google_sql_database_instance.hw10.name
}

resource "google_sql_user" "app" {
  name     = "hw10_app"
  instance = google_sql_database_instance.hw10.name
  host     = "%"
  password = random_password.db.result
}

resource "google_secret_manager_secret" "db" {
  secret_id = "hw10-db-password"
  replication {
    auto {}
  }
  depends_on = [google_project_service.api]
}

resource "google_secret_manager_secret_version" "db" {
  secret      = google_secret_manager_secret.db.id
  secret_data = random_password.db.result
}

resource "google_secret_manager_secret_iam_member" "web" {
  secret_id = google_secret_manager_secret.db.id
  role      = "roles/secretmanager.secretAccessor"
  member    = google_service_account.vm["web"].member
}

resource "google_compute_network" "hw10" {
  name                    = "hw10-network"
  auto_create_subnetworks = false
  depends_on              = [google_project_service.api]
}

resource "google_compute_subnetwork" "hw10" {
  name          = "hw10-subnet"
  ip_cidr_range = "10.128.10.0/24"
  network       = google_compute_network.hw10.id
}

resource "google_compute_firewall" "web" {
  name          = "hw10-http"
  network       = google_compute_network.hw10.id
  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["hw10-web"]
  allow {
    protocol = "tcp"
    ports    = ["8080"]
  }
}

resource "google_compute_firewall" "ssh" {
  name          = "hw10-iap-ssh"
  network       = google_compute_network.hw10.id
  source_ranges = ["35.235.240.0/20"]
  target_tags   = ["hw10-ssh"]
  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_instance" "vm" {
  for_each     = merge({ for zone in local.zones : "web-${zone}" => zone }, { listener = "${var.region}-a" })
  name         = "hw10-${each.key}"
  zone         = each.value
  machine_type = "e2-micro"
  tags         = each.key == "listener" ? ["hw10-ssh"] : ["hw10-ssh", "hw10-web"]

  boot_disk {
    auto_delete = true
    initialize_params {
      image = "debian-cloud/debian-13"
      size  = 10
      type  = "pd-standard"
    }
  }
  network_interface {
    subnetwork = google_compute_subnetwork.hw10.id
    access_config {}
  }
  service_account {
    email  = google_service_account.vm[each.key == "listener" ? "listener" : "web"].email
    scopes = ["cloud-platform"]
  }
  metadata_startup_script = templatefile("${path.module}/startup.sh.tftpl", {
    role          = each.key == "listener" ? "listener" : "web"
    server_code   = filebase64("${path.module}/server.py")
    listener_code = filebase64("${path.module}/listener.py")
    schema        = filebase64("${path.module}/schema.sql")
    requirements  = filebase64("${path.module}/requirements.txt")
    project       = var.project_id
    zone          = each.value
    bucket        = local.bucket
    topic         = google_pubsub_topic.forbidden.id
    subscription  = google_pubsub_subscription.listener.id
    sql           = google_sql_database_instance.hw10.connection_name
    db_name       = google_sql_database.hw10.name
    db_user       = google_sql_user.app.name
    db_secret     = google_secret_manager_secret.db.id
  })
  depends_on = [
    google_project_iam_member.web, google_storage_bucket_iam_member.read_pages,
    google_pubsub_topic_iam_member.publisher, google_pubsub_subscription_iam_member.subscriber,
    google_secret_manager_secret_version.db, google_secret_manager_secret_iam_member.web,
  ]
}

resource "google_compute_instance_group" "web" {
  for_each  = local.zones
  name      = "hw10-web"
  zone      = each.key
  instances = [google_compute_instance.vm["web-${each.key}"].self_link]
}

resource "google_compute_region_health_check" "web" {
  name                = "hw10-http"
  check_interval_sec  = 5
  timeout_sec         = 3
  healthy_threshold   = 2
  unhealthy_threshold = 2
  depends_on          = [google_project_service.api]
  http_health_check {
    port         = 8080
    request_path = "/healthz"
  }
}

resource "google_compute_region_backend_service" "web" {
  name                  = "hw10-web"
  protocol              = "TCP"
  load_balancing_scheme = "EXTERNAL"
  health_checks         = [google_compute_region_health_check.web.id]
  dynamic "backend" {
    for_each = google_compute_instance_group.web
    content {
      group          = backend.value.self_link
      balancing_mode = "CONNECTION"
    }
  }
}

resource "google_compute_address" "web" {
  name       = "hw10-lb"
  depends_on = [google_project_service.api]
}

resource "google_compute_forwarding_rule" "web" {
  name                  = "hw10-lb"
  ip_address            = google_compute_address.web.address
  ip_protocol           = "TCP"
  ports                 = ["8080"]
  load_balancing_scheme = "EXTERNAL"
  backend_service       = google_compute_region_backend_service.web.self_link
}

output "load_balancer_ip" { value = google_compute_address.web.address }
output "pages_bucket" { value = local.bucket }
output "evidence_bucket" { value = google_storage_bucket.hw10["evidence"].name }
output "sql_instance" { value = google_sql_database_instance.hw10.name }
