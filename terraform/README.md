# terraform

VM definitions for the VM-based cluster (libvirt on `home-server` and `home-server2`). Tracked by issue #5.

Terraform creates the VMs. It does not configure anything inside them: OS preparation and kubeadm are done by `ansible/`.

## What it creates

Per libvirt host: one storage pool and one Ubuntu 24.04 cloud image volume.
Per VM: a backing-store disk, a cloud-init disk (user-data, meta-data, network-config) and a domain (Q35, UEFI, two virtio NICs, autostart).

| NIC | Attached to | Address |
|---|---|---|
| `eth0` | existing host bridge (`wired_bridge`, default `br-wired`) | static, from `ip` in the VM map |
| `eth1` | existing libvirt NAT network (`nat_network`, default `default`) | DHCP, default route |

The bridge and the NAT network are prepared on the hosts beforehand. Terraform only references them.
cloud-init sets the hostname, the SSH public key and the addresses. It carries no join token and no private key.

## Layout

```text
versions.tf        Terraform and provider version pins (dmacvicar/libvirt ~> 0.9.9)
variables.tf       hosts, vms, ssh_public_key, image and network inputs
main.tf            one provider alias and one module call per host
outputs.tf         secret-free VM list and the Ansible inventory
modules/vm_host/   resources for one host
cloud-init/        user-data, meta-data, network-config templates
terraform.tfvars.example   example input (documentation addresses only)
```

## Run it

Not run from CI. `plan` and `apply` run from the operator's machine, which reaches each host with `qemu+sshcmd://<ssh alias>/system` using its SSH configuration and `known_hosts`. Host key checking stays on.

```bash
cp terraform.tfvars.example terraform.tfvars   # git-ignored; fill in real values
terraform init
terraform plan                                 # read it before applying
terraform apply
terraform output -raw ansible_inventory > ../ansible/inventory/production/vms.yml
```

- The host account must be in the `libvirt` group, and `br-wired` and the `default` network must exist (host preparation).
- The base image is downloaded by Terraform and uploaded to each host over SSH, so the first apply takes time.
- `ip` is also the Ansible SSH address and the Kubernetes node IP. MAC addresses are derived from its last octet.
- Re-creating a VM: raise its `generation` so cloud-init treats it as a new instance.

## State and secrets

- State is local and git-ignored. Back it up encrypted outside this repository, and apply from one operator at a time (no locking).
- Never commit state, `*.tfvars`, keys, tokens or kubeconfig. `ssh_public_key` is a public key only.
- Outputs hold no credentials. `ansible_inventory` is saved to `ansible/inventory/production/`, which is git-ignored.

## Checks

CI runs `terraform fmt -check` and `terraform validate` (no credentials, no host access). A real `plan` against the hosts is not part of CI.
