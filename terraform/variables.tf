variable "hosts" {
  description = "libvirt hosts. ssh_alias is a Host entry in the operator's ~/.ssh/config; pool_path is the directory used for the storage pool."
  type = map(object({
    ssh_alias = string
    pool_path = string
  }))

  validation {
    condition     = contains(keys(var.hosts), "home-server") && contains(keys(var.hosts), "home-server2")
    error_message = "hosts must define both home-server and home-server2."
  }
}

variable "vms" {
  description = "VMs to create, keyed by VM name (also the Kubernetes node name). host must be a key of var.hosts."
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

  validation {
    condition     = alltrue([for v in values(var.vms) : contains(["control-plane", "worker"], v.role)])
    error_message = "role must be control-plane or worker."
  }

  validation {
    condition     = alltrue([for v in values(var.vms) : contains(keys(var.hosts), v.host)])
    error_message = "host must be a key of var.hosts."
  }

  validation {
    condition = alltrue([
      for v in values(var.vms) :
      v.role != "worker" || (v.target_control_plane == null ? false : contains(keys(var.vms), v.target_control_plane))
    ])
    error_message = "A worker must set target_control_plane to the name of a VM in this map."
  }

  validation {
    condition     = length(distinct([for v in values(var.vms) : v.ip])) == length(var.vms)
    error_message = "VM ip addresses must be unique."
  }
}

variable "ssh_public_key" {
  description = "SSH public key written to the VM default user by cloud-init. Public key only; never a private key."
  type        = string

  validation {
    condition     = can(regex("^(ssh-(ed25519|rsa)|ecdsa-sha2-nistp[0-9]+) ", var.ssh_public_key))
    error_message = "ssh_public_key must be an OpenSSH public key."
  }
}

variable "base_image_url" {
  description = "Ubuntu 24.04 cloud image, already resized to the VM disk size (qemu-img resize). Local file path or URL. Terraform uploads one full copy per VM; an upload cannot change the size."
  type        = string
}

variable "wired_bridge" {
  description = "Existing host bridge for the cluster network (eth0 of every VM). Created by the host preparation step, not by Terraform."
  type        = string
  default     = "br-wired"
}

variable "nat_network" {
  description = "Existing libvirt NAT network for internet access (eth1 of every VM). Not created by Terraform."
  type        = string
  default     = "default"
}

variable "wired_prefix_length" {
  description = "Prefix length of the wired subnet that VM eth0 addresses belong to."
  type        = number
  default     = 24
}
