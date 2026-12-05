# One provider and one module instance per libvirt host.
# Terraform cannot pick a provider dynamically inside for_each,
# so each host is declared explicitly.

provider "libvirt" {
  alias = "home_server"
  uri   = "qemu+sshcmd://${var.hosts["home-server"].ssh_alias}/system"
}

provider "libvirt" {
  alias = "home_server2"
  uri   = "qemu+sshcmd://${var.hosts["home-server2"].ssh_alias}/system"
}

module "home_server" {
  source = "./modules/vm_host"

  providers = {
    libvirt = libvirt.home_server
  }

  host_name           = "home-server"
  pool_path           = var.hosts["home-server"].pool_path
  vms                 = { for name, vm in var.vms : name => vm if vm.host == "home-server" }
  ssh_public_key      = var.ssh_public_key
  base_image_url      = var.base_image_url
  wired_bridge        = var.wired_bridge
  nat_network         = var.nat_network
  wired_prefix_length = var.wired_prefix_length
  cloud_init_dir      = "${path.root}/cloud-init"
}

module "home_server2" {
  source = "./modules/vm_host"

  providers = {
    libvirt = libvirt.home_server2
  }

  host_name           = "home-server2"
  pool_path           = var.hosts["home-server2"].pool_path
  vms                 = { for name, vm in var.vms : name => vm if vm.host == "home-server2" }
  ssh_public_key      = var.ssh_public_key
  base_image_url      = var.base_image_url
  wired_bridge        = var.wired_bridge
  nat_network         = var.nat_network
  wired_prefix_length = var.wired_prefix_length
  cloud_init_dir      = "${path.root}/cloud-init"
}
