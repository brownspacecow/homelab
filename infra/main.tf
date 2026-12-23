locals {
  nodes = {
    for i, ip in var.node_ips : "k3s-${i + 1}" => {
      ip    = ip
      vm_id = var.vm_id_start + i
      first = i == 0
    }
  }
  first_ip = split("/", var.node_ips[0])[0]
}

resource "random_password" "k3s_token" {
  length  = 48
  special = false
}

resource "proxmox_download_file" "ubuntu" {
  node_name    = var.proxmox_node
  datastore_id = var.image_datastore
  content_type = "import"
  url          = "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img"
  file_name    = "noble-server-cloudimg-amd64.qcow2"
  overwrite    = false # don't replace the image each time Ubuntu republishes it
}

resource "proxmox_virtual_environment_file" "cloud_init" {
  for_each     = local.nodes
  node_name    = var.proxmox_node
  datastore_id = var.image_datastore
  content_type = "snippets"

  source_raw {
    file_name = "${each.key}-user-data.yaml"
    data = templatefile("${path.module}/cloud-init.yaml.tftpl", {
      hostname       = each.key
      ssh_public_key = trimspace(var.ssh_public_key)
      k3s_version    = var.k3s_version
      k3s_token      = random_password.k3s_token.result
      first          = each.value.first
      first_ip       = local.first_ip
    })
  }
}

resource "proxmox_virtual_environment_vm" "k3s" {
  for_each  = local.nodes
  name      = each.key
  node_name = var.proxmox_node
  vm_id     = each.value.vm_id
  tags      = ["k3s"]
  on_boot   = true

  agent {
    enabled = true
  }

  cpu {
    cores = var.cores
    type  = "host"
  }

  memory {
    dedicated = var.memory_mb
  }

  disk {
    datastore_id = var.vm_datastore
    import_from  = proxmox_download_file.ubuntu.id
    interface    = "scsi0"
    size         = var.disk_gb
    discard      = "on"
  }

  network_device {
    bridge = var.bridge
  }

  operating_system {
    type = "l26"
  }

  serial_device {}

  initialization {
    datastore_id      = var.vm_datastore
    user_data_file_id = proxmox_virtual_environment_file.cloud_init[each.key].id

    dns {
      servers = var.dns_servers
    }

    ip_config {
      ipv4 {
        address = each.value.ip
        gateway = var.gateway
      }
    }
  }
}
