terraform {
  required_version = ">= 1.8.0"
  # Same protected R2 backend as the control plane, with its own ios-install/ state key.
  backend "s3" {}
  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.22"
    }
  }
}

provider "cloudflare" {}

variable "cloudflare_account_id" {
  type = string
}

variable "cloudflare_zone_id" {
  type = string
}

locals {
  hostname = "install.threading.codes"
  port     = 53187
}

# This credential is used only while the expiring IPA helper runs. No launch daemon or
# routes to MCP, Remote Access, the control plane, or other Mac services are installed.
resource "cloudflare_zero_trust_tunnel_cloudflared" "install" {
  account_id = var.cloudflare_account_id
  name       = "threading-ios-install"
  config_src = "cloudflare"

  lifecycle {
    prevent_destroy = true
  }
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "install" {
  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.install.id
  config = {
    ingress = [
      {
        hostname = local.hostname
        service  = "http://127.0.0.1:${local.port}"
      },
      { service = "http_status:404" }
    ]
  }
}

resource "cloudflare_dns_record" "install" {
  zone_id = var.cloudflare_zone_id
  name    = local.hostname
  content = "${cloudflare_zero_trust_tunnel_cloudflared.install.id}.cfargotunnel.com"
  type    = "CNAME"
  proxied = true
  ttl     = 1
  comment = "Expiring signed iPhone downloads; managed by Threading ios-install infrastructure."
}

output "tunnel_id" {
  value = cloudflare_zero_trust_tunnel_cloudflared.install.id
}

output "hostname" {
  value = local.hostname
}

output "port" {
  value = local.port
}
