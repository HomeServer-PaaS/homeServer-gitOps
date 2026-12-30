# 🏠 홈 VM Kubernetes 클러스터 Ansible 자동화

두 물리 libvirt 호스트의 유선 브리지를 안전장치와 함께 준비하고, 별도로 생성한 Ubuntu VM에 새 kubeadm Control Plane과 Worker를 구성합니다. Controller는 Docker Compose 컨테이너에서 실행합니다. `homeServer-gitOps` 저장소의 `ansible/` 디렉터리이며, 이전 `homeServer-Ansible` 저장소의 내용을 이력과 함께 옮겨 왔습니다. 이 자동화는 기존 물리 클러스터에 Worker를 추가하지 않습니다.

> ⚠️ **실행 전 확인**
>
> `inventory/example/`은 예약 문서 주소와 가짜 별칭만 사용하며 실제 서버에 적용할 수 없습니다. 물리 호스트의 네트워크 변경과 VM의 클러스터 초기화는 실제 서비스에 영향을 줄 수 있으므로, 운영 인벤토리·접속 복구 경로·기존 클러스터의 Pod 통신·호스트별 가용 메모리를 별도 검토한 뒤 한 대씩 실행하세요. 이 문서의 명령은 실행 예시입니다. 실제 적용 기록은 이슈 #23에 있고, 운영 인벤토리와 값은 Git에 없습니다.

## 🧭 한눈에 보기

| 구분 | 내용 |
|---|---|
| 목적 | 새 홈 전용 VM 클러스터의 호스트 브리지, OS·런타임 준비, `kubeadm init`/`join`, 검증 |
| 실행 위치 | Docker Engine과 Compose가 있는 Ansible Controller |
| 대상 | 두 물리 libvirt 호스트와 별도 Control Plane VM 한 대·Worker VM들 |
| 기본 구성 | Ubuntu 24.04 x86_64 · Kubernetes 1.37.0 · containerd 2.3.6 · runc 1.5.2 (예시 버전) |
| VM 수명주기 | 같은 저장소의 `terraform/` (libvirt VM 정의. 인벤토리 출력은 `terraform output -raw ansible_inventory`) |
| 운영 정보 | `inventory/production/`에 보관하며 Git·Docker 이미지에서 제외 |

## 🔄 실행 단계

| 순서 | Playbook | 동작 |
|---|---|---|
| 1 | [host-bridge.yml](playbooks/host-bridge.yml) | 물리 호스트 한 대의 유선 브리지 전환, 시간 제한 롤백과 기존 클러스터 점검 |
| 2 | `terraform/` (같은 저장소) | VM 생성, cloud-init 네트워크·SSH, 비밀 없는 VM 매핑 출력 |
| 3 | [preflight.yml](playbooks/preflight.yml) | 선택한 VM의 사전 상태와 신규 클러스터 경로 확인 (읽기 전용) |
| 4 | [prepare-node.yml](playbooks/prepare-node.yml) | VM에 커널 설정, containerd, kubeadm·kubelet 설치 |
| 5 | [init-control-plane.yml](playbooks/init-control-plane.yml) | 새 VM의 단일 Control Plane 초기화 |
| 6 | 별도 CNI 설치 | 새 클러스터에 CNI를 설치하고 Node IP·Pod 대역을 확인 (이 저장소의 자동화 밖) |
| 7 | [join-worker.yml](playbooks/join-worker.yml) | Worker VM 한 대를 명시한 새 VM Control Plane에 가입 |
| 8 | [verify-node.yml](playbooks/verify-node.yml) | Node/IP/API/kubelet/Pod 상태 및 Worker 간 Pod 통신 확인 |
| 9 | [host-node-exporter.yml](playbooks/host-node-exporter.yml) | 물리 호스트 한 대에 node-exporter 설치 (유선 브리지 주소에서만 수신) |
| 10 | [host-alloy.yml](playbooks/host-alloy.yml) | 물리 호스트 한 대에 Alloy를 설치해 시스템 로그를 클러스터로 전송 |

## 🛡️ 안전장치와 범위

| 항목 | 동작 |
|---|---|
| 대상 제한 | 상태 변경 Playbook은 `--limit`으로 VM 또는 물리 호스트 **한 대**만 지정합니다. 물리 호스트는 `libvirt_hosts`, VM은 `vm_control_planes`/`vm_workers`로 분리합니다. |
| 브리지 롤백 | 변경 전 Netplan 백업과 시간 제한 롤백을 예약합니다. 관리 SSH·유선 경로·기존 클러스터의 Node/Calico/Pod 통신을 검증하지 못하면 롤백 예약을 유지하고 중단합니다. 접속 경로와 방화벽 동작은 실호스트에서 재검증해야 합니다. |
| 기존 상태 | 기존 물리 클러스터에 `kubeadm`을 실행하지 않습니다. VM에서 기존 Kubernetes/런타임 상태를 만나면 reset·재가입·데이터 삭제 없이 중단합니다. |
| 가입 대상 | `target_control_plane`은 신규 VM Control Plane 그룹의 명시적 별칭이어야 합니다. 첫 번째 그룹 호스트를 임의로 고르지 않습니다. |
| 토큰 | 초기화 토큰은 짧은 TTL이며 Worker마다 별도의 단기 토큰을 만듭니다. Worker 토큰과 CA pin은 `0600` 임시 kubeadm 설정으로 전달하고 성공·실패 모두에서 파일을 지웁니다. 비밀을 CLI 인자·Ansible 출력·Git에 남기지 않습니다. |
| 수동 경계 | VM 생성, 물리 호스트의 libvirt 설치·포워딩/NAT 준비, CNI 설치, 앱 이전, 백업과 VM·Node 제거는 자동화하지 않습니다. 기존 Wi-Fi/관리 경로와 라우터 설정은 변경하지 않습니다. |
| 재실행 | `preflight`는 깨끗한 VM에만 사용하고 `prepare-node`와 init/join은 이미 준비·가입된 VM을 다시 변경하지 않습니다. `verify-node`는 재실행 가능하며 Worker 검증용 임시 Pod는 종료 시 삭제합니다. |

## ✅ 시작 전 준비

- Controller의 Docker Engine/Compose, SSH agent, SSH 별칭, `known_hosts`를 준비합니다. 이미지에는 개인키를 넣지 않습니다. VM의 SSH 키는 최초 신뢰 후 변경을 거부하도록 VM 별칭에만 `accept-new`를 쓰며, 물리 호스트는 기존 호스트 키 검사를 유지합니다. 호스트의 `~/.ssh/known_hosts`는 읽기 전용으로 마운트되므로, 새로 신뢰한 VM 키는 Docker 볼륨 `vm_known_hosts`(컨테이너의 `/tmp/ssh/vm/known_hosts`)에 저장됩니다.
- 물리 호스트의 Netplan 원본과 NIC/주소, 별도의 관리 SSH 연결, 유선 상대, 기존 클러스터의 실제 Pod→서비스 통신 검사 대상을 확인합니다. 롤백 타이머를 취소하기 전에 별도 접속 세션에서도 정상 동작을 확인하세요.
- 호스트 준비 변수: 물리 호스트의 `host_vars`에 `bridge_existing_cluster`(bool)를 반드시 명시합니다. 호스트에 `/etc/kubernetes/admin.conf` 또는 `kubelet.conf`가 있으면 `true`여야 하고, `true`이면 `kubectl wait`·`calico-node` rollout·Pod `curl` 검증이 실행됩니다. Calico를 Tigera Operator로 설치한 클러스터는 `bridge_cluster_calico_namespace: calico-system`을 사용합니다(기본값, 예시 `hypervisor-a.yml` 참고).
- 물리 호스트의 IP forwarding 영속화와 libvirt `default` NAT·UFW 공존 여부는 **별도 수동 준비 단계**에서 확인합니다. 브리지 Playbook이 NAT 또는 forwarding을 조용히 설정하지 않습니다.
- 각 물리 호스트의 OS 인식 메모리·실제 가용량·기존 서비스 사용량과 VM 배치 후 여유를 측정합니다. 예시 인벤토리의 주소나 임의의 사양을 운영값으로 간주하지 마세요.
- 새 VM의 유선 주소는 Kubernetes Node IP이며, 별도 libvirt NAT NIC가 기본 인터넷 경로를 제공합니다. VM→새 API `6443`, 새 Control Plane→Worker kubelet `10250`, Calico 사용 시 노드 간 VXLAN UDP `4789` 경로를 검증합니다.

## 🗂️ 운영 인벤토리

공개 예시 `inventory/example/hosts.yml`은 예약 주소·가짜 별칭을 사용합니다. 운영 인벤토리는 `inventory/production/` 아래 별도 파일로 구성해 **디렉터리**를 `-i`로 지정합니다. 예시의 물리 호스트 그룹과 설정을 비공개 `hosts.yml` 및 `host_vars`에 복사하고, 별도 Terraform 프로젝트의 **비밀 없는** VM 매핑을 `vms.yml`로 생성할 수 있습니다. `vms.yml`에는 `vm_control_planes`·`vm_workers`, `ansible_host`, `ansible_user`, ProxyJump, `vm_role`, `kubernetes_node_name`, `kubernetes_node_ip`, Worker의 `target_control_plane`을 넣습니다. Control Plane의 CNI, Pod·Service CIDR, 인증서 SAN과 공통 버전 설정도 비공개 인벤토리에 명시합니다.

```bash
mkdir -p inventory/production
# `terraform/`의 output 형식을 확인한 뒤 비밀 없는 매핑만 기록합니다.
# terraform output -raw ansible_inventory > inventory/production/vms.yml
# 예시 파일은 운영 인벤토리를 작성할 때의 형식 참고용이며 그대로 실행하지 않습니다.
```

운영 Inventory, 자격증명, 실제 호스트 식별자, 인증서, kubeconfig, 토큰은 Git에 올리지 않습니다. SSH 컨테이너 설정은 `compose.yml`/`ansible.cfg`를 참고하세요. VM의 host key가 재생성되어 변경된 경우 기존 키를 검토한 뒤 해당 항목을 볼륨에서 지워 갱신합니다 (`docker compose run --rm ansible ssh-keygen -f /tmp/ssh/vm/known_hosts -R <VM 별칭 또는 주소>`).

## 🚀 실행 방법

모든 예시는 이 저장소의 `ansible/` 디렉터리에서 실행합니다. 예시 별칭은 운영 인벤토리의 해당 VM/호스트 별칭으로 바꿉니다. `inventory/production/`이 없으면 실행하지 마세요.

### 1. Controller 빌드와 접속 확인

읽기 전용으로 실행 환경과 대상 SSH 경로를 확인합니다.

```bash
docker compose build ansible
docker compose run --rm ansible ansible -i inventory/production/ all -m ping --limit vm-cp-01
```

### 2. 물리 호스트 브리지 준비

**유선 Netplan과 필요 시 방화벽을 변경**합니다. 실제 서비스가 있는 호스트를 포함해 한 대씩 수행하고, 롤백 타이머·독립 관리 접속·기존 클러스터 Pod 통신 결과를 직접 확인한 뒤 다음 호스트로 진행합니다. 호스트의 `sudo` 비밀번호가 필요한 경우 `--ask-become-pass`를 사용합니다.

```bash
docker compose run --rm ansible ansible-playbook -i inventory/production/ \
  playbooks/host-bridge.yml --limit hypervisor-a --ask-become-pass
```

### 3. VM 생성과 준비

VM 생성은 별도 Terraform 프로젝트에서 검토된 `plan`으로 수행합니다. 새 VM 한 대에 대해 읽기 전용 preflight를 통과한 후에만 OS를 변경합니다.

```bash
docker compose run --rm ansible ansible-playbook -i inventory/production/ playbooks/preflight.yml --limit vm-cp-01
docker compose run --rm ansible ansible-playbook -i inventory/production/ playbooks/prepare-node.yml --limit vm-cp-01
```

### 4. 신규 Control Plane 초기화

새 VM에만 `kubeadm init`을 실행합니다. CNI 설치 전에는 Node가 `NotReady`일 수 있습니다.

```bash
docker compose run --rm ansible ansible-playbook -i inventory/production/ playbooks/init-control-plane.yml --limit vm-cp-01
docker compose run --rm ansible ansible-playbook -i inventory/production/ playbooks/verify-node.yml --limit vm-cp-01
```

`kubectl`은 Control Plane VM(`vm_role: control-plane`)에만 설치되고 버전은 `kubernetes_package_version`에 고정(hold)됩니다. Worker에는 설치되지 않으므로 클러스터 명령은 Control Plane VM에서 `sudo kubectl --kubeconfig /etc/kubernetes/admin.conf ...`로 실행합니다.

이후 **새 클러스터에** Calico를 별도로 설치합니다. 이 저장소의 자동화는 CNI를 설치하지 않으며, 순서는 다음과 같습니다.

1. Control Plane VM에서 Tigera Operator와 CRD를 설치하고 `Installation`에 새 클러스터의 Pod CIDR(기존 클러스터와 겹치지 않는 대역)과 Node IP 자동 탐지 범위를 지정합니다.
2. `calico-system`의 `calico-node`·`calico-kube-controllers`와 Control Plane의 Ready를 확인합니다.
3. CNI 준비 후 `verify-node.yml --limit vm-cp-01 -e verify_cni_ready=true`로 다시 검증합니다.

루트 `README.md`의 `infrastructure/calico/`와 `argocd/apps/calico.yaml`은 VM 클러스터의 유선 주소 탐지 설정이며 Application으로 등록되어 있습니다. 클러스터를 새로 만들 때는 등록 전에 CIDR 값을 그 클러스터 기준으로 확인합니다.

### 5. Worker 한 대씩 가입·검증

Worker별로 preflight → 준비 → 가입 → 검증을 수행합니다. 검증은 임시 Pod 두 개를 만들어 **양방향 Pod IP 통신**을 확인하고 종료 시 삭제합니다. 실패한 VM을 자동으로 reset·rejoin하지 않습니다.

```bash
docker compose run --rm ansible ansible-playbook -i inventory/production/ playbooks/preflight.yml --limit vm-wk-01
docker compose run --rm ansible ansible-playbook -i inventory/production/ playbooks/prepare-node.yml --limit vm-wk-01
docker compose run --rm ansible ansible-playbook -i inventory/production/ playbooks/join-worker.yml --limit vm-wk-01
docker compose run --rm ansible ansible-playbook -i inventory/production/ playbooks/verify-node.yml --limit vm-wk-01
```

### 6. 물리 호스트 node-exporter

[host-node-exporter.yml](playbooks/host-node-exporter.yml)은 물리 호스트 한 대에 Ubuntu `prometheus-node-exporter` 패키지를 설치합니다. 수신 주소는 `host_vars`의 `wired_address`(유선 브리지 주소)뿐입니다. 패키지가 설치 직후 모든 주소에서 시작하지 않도록 인자 파일과 systemd drop-in을 먼저 씁니다.

| 항목 | 동작 |
|---|---|
| 수신 주소 | `wired_address`의 `9100`만 사용, 설치 후 다른 주소에서 열려 있으면 실패 |
| ufw | 켜져 있으면 `bridge_name`에서 `bridge_wired_subnet`이 `9100`에 접근하는 규칙만 추가 |
| 부팅 | `network-online.target` 뒤에 시작, 브리지 주소가 늦게 생겨도 10초마다 재시도 |
| 추천 패키지 | 설치하지 않음 (`prometheus-node-exporter-collectors` 등) |

```bash
docker compose run --rm ansible ansible-playbook -i inventory/production/ \
  playbooks/host-node-exporter.yml --limit hypervisor-a --ask-become-pass
```

Prometheus 수집 대상 등록은 루트 `README.md`의 관측성 절을 참고하세요.

### 7. 물리 호스트 Alloy

[host-alloy.yml](playbooks/host-alloy.yml)은 물리 호스트 한 대에 Grafana apt 저장소의 `alloy` 패키지를 설치하고, systemd journal을 클러스터의 Alloy로 보냅니다. 클러스터에 `alloy-host-logs` Service가 먼저 배포되어 있어야 합니다. 수신 주소에 접속되지 않으면 호스트를 바꾸기 전에 중단합니다.

| 항목 | 동작 |
|---|---|
| 전송 주소 | 운영 인벤토리의 `host_alloy_receiver_url` (`http://<노드 유선 주소>:<NodePort>`) |
| 수신 포트 | 호스트에서 외부로 여는 포트 없음. Alloy 관리 화면은 `127.0.0.1:12345`만 사용하고, 다른 주소에서 열려 있으면 실패 |
| apt 저장소 | Grafana 저장소에서는 `alloy`의 지정한 버전만 설치 허용. 패키지 목록도 Grafana 저장소만 갱신하므로 호스트의 다른 저장소에 문제가 있어도 설치됨 |
| 권한 | `alloy` 사용자로 실행, `adm`·`systemd-journal` 그룹으로 journal을 읽음 |
| 전송 실패 | 클러스터가 복구될 때까지 재시도하고 이어서 보냄 |

```bash
docker compose run --rm ansible ansible-playbook -i inventory/production/ \
  playbooks/host-alloy.yml --limit hypervisor-a --ask-become-pass
```

## 📁 저장소 구성과 로컬 검사

`playbooks/`는 단계별 실행, `roles/`는 브리지·공통 OS·containerd·Kubernetes 패키지 준비·호스트 node-exporter·호스트 Alloy, `inventory/example/`은 비배포용 예시입니다. CI는 예시 인벤토리를 이용한 문법·정적 검사만 수행하며 홈 호스트에는 접속하지 않습니다.

```bash
docker build -t homelab-ansible-check .
for playbook in playbooks/*.yml; do
  docker run --rm -v "$PWD:/workspace:ro" -w /workspace homelab-ansible-check \
    ansible-playbook -i inventory/example/hosts.yml --syntax-check "$playbook"
done
```
