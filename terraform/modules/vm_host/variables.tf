variable "host_name" {
  description = "libvirt host name, used to name the pool and the base image."
  type        = string
}

variable "pool_path" {
  description = "Directory on the host used as the storage pool."
  type        = string
}

variable "vms" {
  description = "VMs placed on this host."
  type = map(object({
    host                 = string
    role                 = string
    vcpu                 = number
    memory_mib           = number
    disk_gib             = number
    ip                   = string
    target_control_plane = optional(string)
    generation           = optional(number, 1)
  }))
}

variable "ssh_public_key" {
  type = string
}

variable "base_image_url" {
  type = string
}

variable "wired_bridge" {
  type = string
}

variable "nat_network" {
  type = string
}

variable "wired_prefix_length" {
  type = number
}

variable "cloud_init_dir" {
  description = "Directory holding the cloud-init templates."
  type        = string
}
