locals {
  # MAC addresses are derived from the last octet of the VM address:
  # eth0 (wired) 52:54:00:10:00:<hex>, eth1 (NAT) 52:54:00:20:00:<hex>.
  last_octet = { for name, vm in var.vms : name => tonumber(element(split(".", vm.ip), 3)) }
  wired_mac  = { for name, octet in local.last_octet : name => format("52:54:00:10:00:%02x", octet) }
  nat_mac    = { for name, octet in local.last_octet : name => format("52:54:00:20:00:%02x", octet) }
}

resource "libvirt_pool" "this" {
  name = "homelab"
  type = "dir"

  target = {
    path = var.pool_path
  }

  create = {
    build     = true
    start     = true
    autostart = true
  }
}

# Downloaded by Terraform and uploaded to the host pool.
resource "libvirt_volume" "base" {
  name = "ubuntu-24.04-base.qcow2"
  pool = libvirt_pool.this.name

  target = {
    format = {
      type = "qcow2"
    }
  }

  create = {
    content = {
      url = var.base_image_url
    }
  }
}

resource "libvirt_volume" "disk" {
  for_each = var.vms

  name          = "${each.key}.qcow2"
  pool          = libvirt_pool.this.name
  capacity      = each.value.disk_gib
  capacity_unit = "GiB"

  backing_store = {
    path = libvirt_volume.base.path
    format = {
      type = "qcow2"
    }
  }

  target = {
    format = {
      type = "qcow2"
    }
  }
}

resource "libvirt_cloudinit_disk" "this" {
  for_each = var.vms

  name      = "${each.key}-cidata"
  user_data = templatefile("${var.cloud_init_dir}/user-data.tftpl", { ssh_public_key = var.ssh_public_key })
  meta_data = templatefile("${var.cloud_init_dir}/meta-data.tftpl", { name = each.key, generation = each.value.generation })
  network_config = templatefile("${var.cloud_init_dir}/network-config.tftpl", {
    wired_mac     = local.wired_mac[each.key]
    nat_mac       = local.nat_mac[each.key]
    ip            = each.value.ip
    prefix_length = var.wired_prefix_length
  })
}

resource "libvirt_volume" "cidata" {
  for_each = var.vms

  name = "${each.key}-cidata.iso"
  pool = libvirt_pool.this.name

  create = {
    content = {
      url = libvirt_cloudinit_disk.this[each.key].path
    }
  }
}

resource "libvirt_domain" "this" {
  for_each = var.vms

  name        = each.key
  type        = "kvm"
  memory      = each.value.memory_mib
  memory_unit = "MiB"
  vcpu        = each.value.vcpu
  running     = true
  autostart   = true

  os = {
    type         = "hvm"
    type_arch    = "x86_64"
    type_machine = "q35"
    firmware     = "efi"
  }

  devices = {
    disks = [
      {
        driver = {
          type = "qcow2"
        }
        source = {
          volume = {
            pool   = libvirt_pool.this.name
            volume = libvirt_volume.disk[each.key].name
          }
        }
        target = {
          dev = "vda"
          bus = "virtio"
        }
      },
      {
        device = "cdrom"
        driver = {
          type = "raw"
        }
        source = {
          volume = {
            pool   = libvirt_pool.this.name
            volume = libvirt_volume.cidata[each.key].name
          }
        }
        target = {
          dev = "sda"
          bus = "sata"
        }
      },
    ]

    interfaces = [
      {
        model = {
          type = "virtio"
        }
        mac = {
          address = local.wired_mac[each.key]
        }
        source = {
          bridge = {
            bridge = var.wired_bridge
          }
        }
      },
      {
        model = {
          type = "virtio"
        }
        mac = {
          address = local.nat_mac[each.key]
        }
        source = {
          network = {
            network = var.nat_network
          }
        }
      },
    ]
  }
}
