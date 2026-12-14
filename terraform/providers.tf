terraform {
  required_providers {
    proxmox = {
      source  = "bpg/proxmox" 
      version = "~> 0.66"
    }
  }
}


provider "proxmox" {
  endpoint  = var.api_endpoint
  insecure  = true
  api_token = var.pve_api_token

  ssh {
    agent    = false
    username = "root"
    password = var.pve_password 
  }
}