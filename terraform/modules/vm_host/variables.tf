variable "host_name" {
  description = "libvirt host name, used to name the pool and the base image."
  type        = string
}

variable "pool_path" {
  description = "Directory on the host used as the storage pool."
  type        = string
}

variable "qemu_uid" {
  description = "Numeric uid of the account QEMU runs as (Ubuntu libvirt-qemu). Pool files are owned by it, otherwise QEMU cannot open them."
  type        = number
  default     = 64055
}

variable "qemu_gid" {
  description = "Numeric gid of the group QEMU files belong to (Ubuntu kvm group)."
  type        = number
  default     = 994
}

variable "vms" {
  description = "VMs placed on this host."
  type = map(object({
    host                 = string
    role                 = string
    vcpu                 = number
    memory_mib           = number
    ip                   = string
    target_control_plane = optional(string)
    generation           = optional(number, 1)
    longhorn_disk        = optional(string)
    var_disk             = optional(string)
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
