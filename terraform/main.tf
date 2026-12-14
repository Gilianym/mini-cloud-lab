resource "proxmox_virtual_environment_file" "cloud_config" {
  content_type = "snippets"
  datastore_id = "local"
  node_name    = "pve"


  source_raw {
    file_name = "cloud-init-web.yaml"
    data      = <<-EOF
      #cloud-config
      ssh_authorized_keys:
        - ${trimspace(var.var_key[0])}
      packages:
        - qemu-guest-agent
      runcmd:
        - systemctl enable --now qemu-guest-agent
    EOF
  }
}

resource "proxmox_virtual_environment_vm" "servidor_web" {
  name        = "terraform-provider-proxmox-ubuntu-vm"
  description = "Managed by Terraform"
  tags        = ["terraform", "ubuntu"]

  node_name = "pve"

  clone {
    vm_id = 9000
    full  = true
  }

  agent {
    enabled = true
  }

  cpu {
    cores = 2
  }

  memory {
    dedicated = 6144
  }

  disk {
    datastore_id = "local-lvm"
    interface    = "scsi0"
    size         = 40   
  }

  network_device {
    bridge = "vmbr0"
  }

  initialization {
    ip_config {
      ipv4 {
        address = "192.168.1.50/24"
        gateway = "192.168.1.1"    
      }

    }
    user_account {
      username = var.var_username
      keys     = var.var_key

    }
    user_data_file_id = proxmox_virtual_environment_file.cloud_config.id
  }

}

resource "proxmox_virtual_environment_vm" "servidor_web1" {
  name        = "terraform-provider-proxmox-ubuntu-vm1"
  description = "Managed by Terraform"
  tags        = ["terraform", "ubuntu"]

  node_name = "pve"

  clone {
    vm_id = 9000
    full  = true
  }

  agent {
    enabled = true
  }

  cpu {
    cores = 2
  }

  memory {
    dedicated = 6144
  }

  disk {
    datastore_id = "local-lvm"
    interface    = "scsi0" 
    size         = 40     
  }

  network_device {
    bridge = "vmbr0"
  }

  initialization {
    ip_config {
      ipv4 {
        address = "192.168.1.51/24"
        gateway = "192.168.1.1"   
      }

    }
    user_account {
      username = var.var_username
      keys     = var.var_key
    }
    user_data_file_id = proxmox_virtual_environment_file.cloud_config.id
  }

}

resource "proxmox_virtual_environment_vm" "servidor_web2" {
  name        = "terraform-provider-proxmox-ubuntu-vm2"
  description = "Managed by Terraform"
  tags        = ["terraform", "ubuntu"]

  node_name = "pve"

  clone {
    vm_id = 9000
    full  = true
  }

  agent {
    enabled = true
  }

  cpu {
    cores = 2
  }

  memory {
    dedicated = 6144
  }

  disk {
    datastore_id = "local-lvm"
    interface    = "scsi0"
    size         = 40  
  }

  network_device {
    bridge = "vmbr0"
  }

  initialization {
    ip_config {
      ipv4 {
        address = "192.168.1.52/24"
        gateway = "192.168.1.1"  
      }

    }
    user_account {
      username = var.var_username
      keys     = var.var_key
    }
    user_data_file_id = proxmox_virtual_environment_file.cloud_config.id
  }

}

