# terraform

VM definitions for the VM-based cluster (libvirt on `home-server` and `home-server2`). Tracked by issue #5.

Terraform creates the VMs. It does not configure anything inside them: OS preparation and kubeadm are done by `ansible/`.

## What it creates

Per libvirt host: one directory storage pool owned by the QEMU user and group of the host.
Per VM: an independent disk (a full copy of the prepared Ubuntu 24.04 cloud image, no backing store), a cloud-init disk (user-data, meta-data, network-config) and a domain (Q35, UEFI with ACPI, two virtio NICs, autostart).

The domain refers to its disks by file path, not by pool and volume name. On Ubuntu 24.04 hosts, libvirt's AppArmor helper writes no disk rules for `type='volume'` disks, and QEMU then fails with `Permission denied`.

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
- Prepare the base image once on the operator's machine, and point `base_image_url` at it. An upload cannot change the image size, so resize it first (the disk size of every VM is the size of this image):

  ```bash
  curl -LO https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img
  qemu-img convert -O qcow2 noble-server-cloudimg-amd64.img noble-20g.qcow2
  qemu-img resize noble-20g.qcow2 20G
  ```

- Optional per-VM block disks: `longhorn_disk` is attached as `vdb` (serial `longhorn`, for Longhorn data) and `var_disk` as `vdc` (serial `var`, for `/var`). Both are host LVM devices such as `/dev/ubuntu-vg/lv-wk-01-longhorn`. Inside the VM they appear as `/dev/disk/by-id/virtio-longhorn` and `/dev/disk/by-id/virtio-var`. They hold no filesystem until the VM formats them. Do not attach them by hand with `virsh attach-disk`, because the next apply may remove them.
- The image is uploaded to each host over SSH once per VM, so the first apply takes time.
- `pool_path` should be under `/var/lib/libvirt/images/` on Ubuntu hosts. Terraform creates the directory with the pool.
- Pool permissions cannot be changed in place by the provider. Changing them re-creates the pool resources.
- If a VM fails to start, libvirt keeps a defined domain that is not in the state. Remove it with `virsh undefine --nvram <name>` before the next apply.
- `-target` on a `for_each` resource still creates all instances of its dependencies. Check `terraform plan` afterwards.
- `ip` is also the Ansible SSH address and the Kubernetes node IP. MAC addresses are derived from its last octet.
- Re-creating a VM: raise its `generation` so cloud-init treats it as a new instance.

## State and secrets

- State is local and git-ignored. Back it up encrypted outside this repository, and apply from one operator at a time (no locking).
- Never commit state, `*.tfvars`, keys, tokens or kubeconfig. `ssh_public_key` is a public key only.
- Outputs hold no credentials. `ansible_inventory` is saved to `ansible/inventory/production/`, which is git-ignored.

## Checks

CI runs `terraform fmt -check` and `terraform validate` (no credentials, no host access). A real `plan` against the hosts is not part of CI.
