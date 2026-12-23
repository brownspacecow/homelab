variable "proxmox_endpoint" {
  type = string
}

variable "proxmox_api_token" {
  type      = string
  sensitive = true
}

variable "proxmox_node" {
  type    = string
  default = "pve"
}

variable "image_datastore" {
  type        = string
  default     = "local"
  description = "Needs the 'import' and 'snippets' content types."
}

variable "vm_datastore" {
  type    = string
  default = "local-lvm"
}

variable "bridge" {
  type    = string
  default = "vmbr0"
}

variable "gateway" {
  type = string
}

variable "dns_servers" {
  type = list(string)
}

variable "node_ips" {
  type        = list(string)
  description = "Three unused static IPs in CIDR form, outside the DHCP pool."
  validation {
    condition     = length(var.node_ips) == 3
    error_message = "Provide exactly 3 IPs."
  }
}

variable "ssh_public_key" {
  type = string
}

variable "k3s_version" {
  type    = string
  default = "v1.36.8+k3s1"
}

variable "vm_id_start" {
  type    = number
  default = 201
}

variable "cores" {
  type    = number
  default = 2
}

variable "memory_mb" {
  type    = number
  default = 4096
}

variable "disk_gb" {
  type    = number
  default = 40
}
