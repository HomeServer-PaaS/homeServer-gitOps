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

    permissions = {
      mode  = "0755"
      owner = tostring(var.qemu_uid)
      group = tostring(var.qemu_gid)
    }
  }

  create = {
    build     = true
    start     = true
    autostart = true
  }
}

# Each VM gets its own full copy of the prepared cloud image (no backing store).
# This keeps one disk per VM independent of a shared base volume.
# The image is resized beforehand, because an upload cannot change the size.
# The domain refers to the disks by file path (see libvirt_domain below).
resource "libvirt_volume" "disk" {
  for_each = var.vms

  name = "${each.key}.qcow2"
  pool = libvirt_pool.this.name

  target = {
    format = {
      type = "qcow2"
    }

    permissions = {
      mode  = "0640"
      owner = tostring(var.qemu_uid)
      group = tostring(var.qemu_gid)
    }
  }

  create = {
    content = {
      url = var.base_image_url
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

  target = {
    permissions = {
      mode  = "0640"
      owner = tostring(var.qemu_uid)
      group = tostring(var.qemu_gid)
    }
  }

  create = {
    content = {
      url = libvirt_cloudinit_disk.this[each.key].path
    }
  }
}

# Disks use `source.file` on purpose. With `source.volume`, libvirt's AppArmor
# helper wrote no rules for the disk files on Ubuntu 24.04 hosts and QEMU failed
# with "Permission denied".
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

  features = {
    acpi = true
  }

  # The default virtual CPU (qemu64) lacks x86-64-v2, which current container
  # images such as the Tigera operator require.
  cpu = {
    mode = "host-passthrough"
  }

  devices = {
    disks = concat(
      [
        {
          driver = {
            type = "qcow2"
          }
          source = {
            file = {
              file = libvirt_volume.disk[each.key].path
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
            file = {
              file = libvirt_volume.cidata[each.key].path
            }
          }
          target = {
            dev = "sda"
            bus = "sata"
          }
        },
      ],
      [
        for dev in compact([each.value.longhorn_disk]) : {
          driver = {
            name  = "qemu"
            type  = "raw"
            cache = "none"
            io    = "native"
          }
          source = {
            block = {
              dev = dev
            }
          }
          target = {
            dev = "vdb"
            bus = "virtio"
          }
          serial = "longhorn"
        }
      ],
      [
        for dev in compact([each.value.var_disk]) : {
          driver = {
            name  = "qemu"
            type  = "raw"
            cache = "none"
            io    = "native"
          }
          source = {
            block = {
              dev = dev
            }
          }
          target = {
            dev = "vdc"
            bus = "virtio"
          }
          serial = "var"
        }
      ],
    )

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
