locals {
  # Secret-free VM list. No key, token, or kubeconfig is ever part of it.
  vm_list = {
    for name, vm in var.vms : name => {
      host                 = vm.host
      role                 = vm.role
      ssh_address          = vm.ip
      node_ip              = vm.ip
      target_control_plane = vm.target_control_plane
    }
  }

  inventory_hosts = {
    for name, vm in var.vms : name => merge(
      {
        ansible_host            = vm.ip
        ansible_user            = "ubuntu"
        ansible_ssh_common_args = "-o ProxyJump=${var.hosts[vm.host].ssh_alias} -o StrictHostKeyChecking=accept-new"
        vm_role                 = vm.role
        kubernetes_node_name    = name
        kubernetes_node_ip      = vm.ip
      },
      vm.role == "worker" ? { target_control_plane = vm.target_control_plane } : {}
    )
  }

  ansible_inventory = {
    all = {
      children = {
        vm_control_planes = {
          hosts = { for name, vm in var.vms : name => local.inventory_hosts[name] if vm.role == "control-plane" }
        }
        vm_workers = {
          hosts = { for name, vm in var.vms : name => local.inventory_hosts[name] if vm.role == "worker" }
        }
      }
    }
  }
}

output "vms" {
  description = "VM name, host, role, SSH address, node address and target control plane. No credentials."
  value       = local.vm_list
}

output "ansible_inventory" {
  description = "Ansible inventory (vms.yml) for the VMs. Save it as ansible/inventory/production/vms.yml, which is git-ignored."
  value       = yamlencode(local.ansible_inventory)
}
