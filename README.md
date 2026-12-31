# 🏠 homeServer-gitOps: Kubernetes GitOps 구성 관리

Argo CD로 자기소개 웹 앱, Traefik Ingress Controller, Cloudflare Tunnel Connector와 Calico 네트워크 설정을 관리하는 Kubernetes GitOps 저장소입니다. 홈서버의 VM 노드를 만드는 Terraform·Ansible 코드도 함께 두며, 최초 연결과 서비스 상태 확인 절차를 정리합니다.

클러스터는 물리 PC 두 대(`home-server`, `home-server2`)에 libvirt VM을 두 대씩 올린 4대(Control Plane 1대, Worker 3대)로 구성됩니다. 물리 호스트를 노드로 쓰던 이전 클러스터는 VM 클러스터로 대체해 철거했고(이슈 #23), 아래 내용은 모두 VM 클러스터 기준입니다.

> ⚠️ **운영 전에 확인하세요**
>
> Secret은 SOPS로 암호화한 파일만 Git에 둡니다(「🔐 Secret 관리 (SOPS)」). 복호화에 쓰는 age 개인 키(`argocd/sops-age`)는 Git에 없으므로 새 클러스터에서는 Argo CD 설치 전에 직접 만듭니다. Calico 주소 탐지 설정은 적용하는 순간 노드 간 통신 경로가 바뀔 수 있으므로, 새 클러스터에서는 Worker를 합류시키기 전에 먼저 선언하고 노드 주소를 확인합니다.

## 🧭 한눈에 보기

| 구분 | 내용 |
|---|---|
| 목적 | 자기소개 웹 앱, Traefik Ingress Controller, Cloudflare Tunnel Connector 및 Calico 네트워크 설정 관리 |
| 실행 위치 | 홈서버 VM Kubernetes 클러스터의 Argo CD |
| 노드 | Control Plane VM 1대 + Worker VM 3대 (Terraform으로 생성, Ansible로 구성) |
| 관리 대상 | 핵심 Argo CD Applications(Longhorn 저장소 포함)와 앱별 GitOps PR로 추가되는 workload |
| 고정 버전 | Argo CD `v3.6.1` · Traefik Helm chart `42.3.1` · cloudflared `2026.10.7` (2 replica) |
| 관리하지 않는 것 | Cloudflare Dashboard의 Tunnel·Published Application 설정, SOPS age 개인 키(`argocd/sops-age`) |

## 🧱 클러스터 구성

![물리 PC 두 대와 각 PC의 VM 두 대, 유선 LAN으로 연결된 Kubernetes 클러스터 토폴로지](docs/images/00-cluster-topology.png)

| 물리 PC | VM | 역할 |
|---|---|---|
| `home-server` | `wk-01`, `wk-02` | Worker |
| `home-server` | `wk-04` | Worker (관측성 전용, taint `workload=observability:NoSchedule`) |
| `home-server2` | `cp-01` | Control Plane (etcd, API 서버) |
| `home-server2` | `wk-03` | Worker |

각 VM은 NIC 두 개를 가집니다. `eth0`은 호스트의 유선 브리지(`br-wired`)에 붙어 노드 주소가 되고, `eth1`은 libvirt NAT 네트워크로 기본 경로를 담당합니다. 두 PC의 브리지는 같은 유선 LAN에 있어 Calico VXLAN이 노드 간 Pod 통신을 잇습니다.

## 🛠️ VM 노드 반자동 생성

![Terraform이 VM을 만들고, 출력한 YAML 인벤토리로 Ansible이 노드를 구성한 뒤 Argo CD가 클러스터 내용을 관리하는 반자동 흐름](docs/images/03-vm-automation.png)

VM 노드는 Terraform(HCL), Ansible Playbook, YAML 선언을 조합해 만듭니다. 각 도구는 맡은 계층만 처리하고, 단계 사이의 확인은 사람이 합니다.

| 단계 | 도구 | 하는 일 | 사람이 하는 일 |
|---|---|---|---|
| ① VM 생성 | Terraform (`terraform/`) | `vms` 맵을 읽어 libvirt 풀·디스크·VM을 만들고, cloud-init(YAML)로 hostname·SSH 공개키·고정 주소를 넣음 | `terraform plan`을 읽고 `apply` 승인 |
| ② 인벤토리 출력 | Terraform → Ansible | `terraform output -raw ansible_inventory`가 비밀 없는 `vms.yml`을 만듦 | 결과를 `inventory/production/`(Git 제외)에 저장 |
| ③ 노드 구성 | Ansible (`ansible/`) | `preflight` → `prepare-node` → `init-control-plane`/`join-worker` → `verify-node` | `--limit`으로 VM 한 대씩 지정하고 결과 확인 |
| ④ 클러스터 내용 | Argo CD (`argocd/`, `apps/`, `infrastructure/`) | `root` Application을 등록하면 `argocd/apps/`의 Application과 `main`의 YAML을 자동 동기화 | Calico 수동 설치(init 후, Worker 가입 전), `sops-age` 키 Secret 생성, `root` 등록 |

자동화는 단계 안에서만 돕니다. 물리 호스트 브리지, plan 검토, CNI 설치, 백업, VM·Node 제거는 자동화하지 않았고, 실패한 VM을 자동으로 reset하거나 다시 가입시키지도 않습니다. Terraform과 Ansible은 Argo CD 추적 밖이며, 실행 방법과 안전장치는 [terraform/README.md](terraform/README.md)와 [ansible/README.md](ansible/README.md)에 있습니다.

## 💾 저장소 구성 (호스트 LVM → VM → Longhorn → PV)

### 호스트 LVM과 VM 디스크

![호스트의 LVM 논리 볼륨을 VM의 블록 디스크로 붙이는 구조](docs/images/04-storage-lvm-vm.png)

두 호스트 모두 볼륨 그룹 `ubuntu-vg` 하나에서 논리 볼륨(LV)을 나눠 씁니다.

| LV | 크기 | 용도 |
|---|---|---|
| `ubuntu-lv` | 50G | 호스트 루트 |
| `lv-vm-os` | 50G | VM OS 디스크 파일(qcow2) 보관 |
| `lv-<VM>-longhorn` | 150G | VM의 Longhorn 데이터 디스크 (`wk-01`~`wk-03`) |
| `lv-wk-04-longhorn` | 50G | `wk-04`의 Longhorn 데이터 디스크 (관측성 데이터 전용) |
| `lv-<VM>-var` | 20G | VM의 `/var` 디스크 (`cp-01`, `wk-01`~`wk-04`) |

- OS 디스크(`vda`, 20G)는 `lv-vm-os` 안의 qcow2 파일입니다.
- Longhorn·`/var` LV는 파일 없이 raw 블록 장치로 VM에 붙습니다(`vdb`, `vdc`). Terraform의 `longhorn_disk`, `var_disk` 입력에 장치 경로를 적습니다.
- VM 안에서 `vdb`는 ext4로 `/mnt/longhorn`에, `vdc`는 ext4로 `/var`에 마운트됩니다.
- 남은 VG 여유는 `home-server` 약 418G, `home-server2` 약 184G입니다. 용량을 늘릴 때 이 여유에서 LV를 만들거나 키웁니다.

### Longhorn이 PV를 만드는 흐름

![PVC 요청부터 PV 생성, 복제본 배치, Pod 마운트까지의 Longhorn 흐름](docs/images/05-storage-pv-flow.png)

1. PVC가 `storageClassName: longhorn-db`를 지정합니다.
2. Longhorn CSI provisioner가 PVC를 감지해 Longhorn 볼륨을 만듭니다.
3. PV가 자동 생성되어 PVC와 묶입니다.
4. Pod가 PVC 이름으로 볼륨을 참조합니다.
5. 복제본 2개가 서로 다른 호스트(zone)의 `/mnt/longhorn`에 놓입니다. `cp-01`에는 Longhorn 디스크가 없습니다.
6. Pod가 뜬 노드에서 engine이 `/dev/longhorn/pvc-…` 장치로 볼륨을 붙이고 Pod에 마운트합니다.

`longhorn-db`는 `reclaimPolicy: Retain`이라 PVC를 지워도 PV와 데이터가 남습니다.

### 관측성 전용 노드 (`wk-04`)

`wk-04`에는 Prometheus·Loki 같은 관측성 Pod만 둡니다. 다른 Pod는 taint 때문에 이 노드에 오지 않고, 관측성 Pod는 `workload=observability` 선택자와 toleration을 함께 씁니다.

| StorageClass | 복제본 | 디스크 | 회수 |
|---|---|---|---|
| `longhorn-observability` | 1 | `observability` 태그 디스크(`wk-04`)만 | `Delete` |

Longhorn 설정 `allow-empty-disk-selector-volume: false`로 디스크 선택자가 없는 볼륨(`longhorn-db` 등)은 태그 붙은 `wk-04` 디스크에 복제본을 두지 않습니다.

`wk-04`를 다시 만들면 가입 뒤 아래 라벨·taint·Longhorn 디스크 설정을 다시 붙입니다. Longhorn 주석은 디스크가 아직 없는 노드에서만 적용되므로 `create-default-disk` 라벨보다 먼저 붙입니다.

```bash
kubectl label node wk-04 workload=observability topology.kubernetes.io/zone=home-server
kubectl taint node wk-04 workload=observability:NoSchedule
kubectl annotate node wk-04 \
  node.longhorn.io/default-disks-config='[{"path":"/mnt/longhorn","allowScheduling":true,"tags":["observability"]}]'
kubectl label node wk-04 node.longhorn.io/create-default-disk=config
```

## 📈 관측성 (`monitoring`)

`kube-prometheus-stack` 차트 `96.10.0`으로 Prometheus·Alertmanager·Grafana·kube-state-metrics·node-exporter를 배포합니다. 설정값은 `infrastructure/observability/kube-prometheus-stack/values.yaml`에 있습니다.

| 구성 요소 | 위치 | 저장 |
|---|---|---|
| Prometheus·Alertmanager·Grafana·Operator·kube-state-metrics | `wk-04` | Prometheus만 `longhorn-observability` 10Gi (보관 7일) |
| node-exporter | 모든 노드 (DaemonSet) | 없음 |
| node-exporter (물리 호스트) | `home-server`, `home-server2` (Ubuntu 패키지, `ansible/playbooks/host-node-exporter.yml`) | 없음 |
| Loki (`grafana/loki` `7.8.0`, SingleBinary) | `wk-04` | `longhorn-observability` 10Gi (보관 3일) |
| Alloy (`grafana/alloy` `1.17.0`) | 모든 노드 (DaemonSet) | 읽은 위치를 노드의 `/var/lib/alloy`에 저장 |
| Alloy (물리 호스트) | `home-server`, `home-server2` (Grafana apt 패키지 `1.23.0-1`, `ansible/playbooks/host-alloy.yml`) | 읽은 위치를 호스트의 `/var/lib/alloy`에 저장 |

물리 호스트의 node-exporter는 유선 브리지(`br-wired`) 주소에서만 9100을 엽니다. Prometheus는 이 주소를 `prometheus-host-targets` Secret의 수집 설정으로 읽습니다. 수집 결과는 VM과 같은 `job="node-exporter"`로 모이고, 물리 호스트에는 `host_type="physical"` 라벨이 붙습니다.

Alloy는 노드의 Pod 로그(`/var/log/pods`)와 시스템 로그(`/var/log/journal`)를 읽기 전용으로 읽어 Loki로 보냅니다. Pod 로그의 Loki 라벨은 `cluster`(`homeserver`), `namespace`, `app`, `pod`, `container`, `node`만 씁니다. 3일이 지난 로그는 Loki compactor가 지웁니다. Grafana에는 `Loki` 데이터소스가 추가되어 Explore에서 `{namespace="self-introduction"}`처럼 검색합니다.

시스템 로그의 Loki 라벨은 `cluster`, `job`(`system-journal`), `host_type`(`vm`, `physical`), `node`, `unit`(systemd 서비스), `level`(심각도)만 씁니다. VM 노드 로그는 `{job="system-journal", host_type="vm"}`, 물리 호스트 로그는 `{job="system-journal", host_type="physical"}`로 검색합니다. kubelet과 containerd는 오류도 journal에 `info`로 남기므로 Alloy가 본문을 보고 `level`을 `error`나 `warning`으로 바꿉니다.

물리 호스트의 Alloy는 시스템 로그를 클러스터의 Alloy로 보내고, 클러스터의 Alloy가 Loki로 넘깁니다. 입구는 `alloy-host-logs` Service(NodePort `31350`)입니다. 이 포트는 로그를 받기만 하고 조회는 할 수 없으며, `alloy` NetworkPolicy가 유선 내부망에서 온 접속만 허용합니다. Loki는 인증이 없으므로 클러스터 밖에 열지 않습니다. 클러스터가 멈춰 있으면 호스트의 Alloy가 전송을 계속 재시도하고, 복구되면 밀린 로그를 이어서 보냅니다.

Grafana의 차트 기본 대시보드는 `defaultDashboardsEnabled: false`로 배포하지 않습니다. 직접 만든 대시보드는 `infrastructure/observability/dashboards/grafana-custom-dashboards.yaml`의 ConfigMap 하나에 모으고, `observability-dashboards` Application이 동기화합니다. 대시보드는 `data`의 `이름.json` 항목 하나입니다. Grafana 사이드카가 `grafana_dashboard: "1"` 라벨이 붙은 ConfigMap을 찾아 JSON을 읽습니다. Grafana는 영구 저장소가 없고 UI 저장도 막혀 있으므로, UI에서 만든 대시보드는 JSON으로 내보내 이 ConfigMap에 넣어야 남습니다. ConfigMap 데이터는 1MiB를 넘을 수 없어서, 넘으면 ConfigMap을 나누고 같은 라벨을 붙입니다. 직접 만든 대시보드에는 모두 `custom` 태그를 붙여 Grafana 목록에서 태그로 걸러 볼 수 있습니다.

| 대시보드 | 내용 |
|---|---|
| 굶지마MZ 로그·메트릭 | `dont-starve-mz` 네임스페이스의 Pod 상태·재시작·CPU·메모리·PVC 사용률과 Pod 로그 |
| VM 노드 메트릭 | VM 노드의 Ready 상태, CPU·메모리·CPU Steal·Disk 사용 시간·Disk 처리량, VM 노드 시스템 로그 |
| 물리 호스트 메트릭 | 물리 호스트의 CPU·NVMe·GPU·메인보드 온도, CPU·메모리·Disk 사용 시간·Disk 처리량, 물리 호스트 시스템 로그 |
| 미들웨어 (Longhorn·Traefik·CoreDNS·API Server) | Longhorn Volume·Disk 상태와 IOPS·지연, Traefik 요청 수·5xx 비율·지연, CoreDNS 요청·지연, kube-apiserver 요청·지연 |

Traefik 메트릭은 Traefik 차트 values의 `metrics.prometheus.service`·`serviceMonitor`로 수집합니다. 메트릭 Service `traefik-metrics`와 ServiceMonitor `traefik`이 `traefik` 네임스페이스에 만들어지고, Prometheus가 이를 찾아 수집합니다. 이 변경으로 Traefik Pod 어노테이션(`prometheus.io/*`)이 사라져 Traefik Pod가 롤링 업데이트됩니다.

Slack에는 `severity="critical"`이고 `notify="slack"` 라벨이 붙은 알림만 갑니다. 차트 기본 규칙과 `warning`은 Slack으로 보내지 않고 Prometheus `ALERTS` 시계열에만 남깁니다. controller-manager·scheduler·etcd·kube-proxy는 메트릭을 `127.0.0.1`에만 열기 때문에 수집하지 않습니다.

직접 만든 알림 규칙은 `infrastructure/observability/rules/`에 있고 `observability-rules` Application이 동기화합니다. 이름은 차트 기본 규칙과 겹치지 않게 `HomeServer`로 시작합니다.

| 알림 | 조건 | 지속 | 심각도 |
|---|---|---|---|
| `HomeServerNodeNotReady` | Node가 Ready가 아님 | 5분 | critical |
| `HomeServerAPIServerDown` | 응답하는 API 서버 없음 | 2분 | critical |
| `HomeServerPodRestarting` | 15분 안에 3회 이상 재시작 | 즉시 | critical |
| `HomeServerDeploymentUnavailable`·`HomeServerStatefulSetUnavailable` | Ready Pod 없음 | 5분 | critical |
| `HomeServerDiskSpaceLow` | 파일시스템 여유 10% 미만 | 15분 | warning |
| `HomeServerMemoryPressure` | 메모리 사용 90% 초과 | 15분 | warning |

Pod 알림 대상 네임스페이스는 `dont-starve-mz`, `self-introduction`, `argocd`, `traefik`, `cloudflare`, `monitoring`입니다.

Slack webhook URL(`alertmanager-slack`), Grafana 관리자 계정(`grafana-admin`), 물리 호스트 수집 대상(`prometheus-host-targets`)은 SOPS로 암호화해 `secrets/monitoring/`에 둡니다. 값을 바꾸는 방법은 「🔐 Secret 관리 (SOPS)」를 따릅니다.

Alertmanager Pod는 `alertmanager-slack` Secret을 마운트하므로, 새 클러스터에서는 `sops-secrets` Application이 Secret을 만든 뒤에 Pod가 시작됩니다.

`prometheus-host-targets`의 `host-targets.yaml`은 아래 형식의 수집 설정입니다.

```yaml
- job_name: node-exporter
  static_configs:
    - targets: ["<home-server br-wired 주소>:9100"]
      labels:
        host_type: physical
    - targets: ["<home-server2 br-wired 주소>:9100"]
      labels:
        host_type: physical
```

관리 화면은 Ingress로 공개하지 않습니다. 클러스터에 접근할 수 있는 곳에서 `port-forward`로 엽니다.

```bash
kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80
kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090
kubectl -n monitoring port-forward svc/kube-prometheus-stack-alertmanager 9093:9093
```

## 🔄 동기화 구조

![homeServer-gitOps의 main 브랜치를 읽은 Argo CD가 Applications를 클러스터에 적용하는 구조](docs/images/02-gitops-sync.png)

| Application | 경로 | 동기화 정책 | 배포 대상 |
|---|---|---|---|
| `self-introduction` | `apps/self-Intruduction` | 자동 동기화 · prune · self-heal | 웹 앱 (`self-introduction` 네임스페이스) |
| `traefik` | Helm chart `42.3.1` + `infrastructure/traefik/values.yaml` | 자동 동기화 · prune · self-heal | Traefik (`traefik` 네임스페이스) |
| `cloudflared` | `infrastructure/cloudflared` | 자동 동기화 · prune · self-heal | Tunnel Connector (`cloudflare` 네임스페이스) |
| `calico-network` | `infrastructure/calico` | self-heal · prune 끔 · server-side apply | `Installation/default`의 노드 주소 탐지 |
| `kube-prometheus-stack` | Helm chart `96.10.0` + `infrastructure/observability/kube-prometheus-stack/values.yaml` | 자동 동기화 · prune · self-heal · server-side apply | 메트릭·알림 (`monitoring` 네임스페이스) |
| `observability-rules` | `infrastructure/observability/rules` | 자동 동기화 · prune · self-heal | 직접 만든 알림 규칙 (`monitoring` 네임스페이스) |
| `observability-dashboards` | `infrastructure/observability/dashboards` | 자동 동기화 · prune · self-heal · server-side apply | 직접 만든 Grafana 대시보드 (`monitoring` 네임스페이스) |
| `loki` | Helm chart `7.8.0` + `infrastructure/observability/loki/values.yaml` | 자동 동기화 · prune · self-heal | 로그 저장 (`monitoring` 네임스페이스) |
| `alloy` | Helm chart `1.17.0` + `infrastructure/observability/alloy/values.yaml` | 자동 동기화 · prune · self-heal | 노드별 Pod 로그·시스템 로그 수집 (`monitoring` 네임스페이스) |

표에는 핵심 인프라 Application을 적었습니다.
앱 workload Application은 게시된 image identity를 포함하는 앱별 GitOps PR로 추가할 수 있습니다.

Git 소스의 `targetRevision`은 모두 `main`이고, Traefik의 Helm chart 소스는 `42.3.1`로 고정되어 있습니다. Application 정의(`argocd/apps/`)는 App of Apps 방식의 `root` Application이 `main`에서 동기화하므로, 정의를 추가·수정·삭제할 때는 PR을 `main`에 병합합니다. `root` 자신의 정의(`argocd/bootstrap/root.yaml`)는 동기화 대상이 아니라서 바꾸면 `kubectl apply`로 직접 적용합니다. 설치와 도입 절차는 「최초 연결 순서」의 `root` Application 등록을 따릅니다.

## 🔐 Secret 관리 (SOPS)

Secret은 운영자 PC에서 [SOPS](https://github.com/getsops/sops)와 age 공개키로 암호화해 `secrets/`에 둡니다. Argo CD repo-server의 [KSOPS](https://github.com/viaduct-ai/kustomize-sops)가 동기화할 때 age 개인 키로 복호화해 Secret을 만듭니다.

```text
운영자 PC: sops edit / sops encrypt (age 공개키, .sops.yaml)
   ▼ PR 병합 (main)
secrets/<namespace>/<이름>.sops.yaml
   ▼ sops-secrets Application
repo-server: kustomize build secrets/ → generator → ksops (age 개인 키로 복호화)
   ▼
각 namespace의 Secret
```

- `.sops.yaml`은 `secrets/` 아래 `*.sops.yaml`의 `data`만 암호화합니다. `apiVersion`·`metadata`·`kind`·`type`은 평문이라 PR에서 어떤 Secret이 바뀌었는지 보입니다.
- `sops-secrets` Application은 각 Secret의 `metadata.namespace`로 여러 namespace에 Secret을 만듭니다. 전환 기간이라 prune은 끄고 self-heal만 켰습니다.
- 클러스터 안의 Secret은 이전과 같이 Base64로만 저장됩니다. 암호화로 보호되는 곳은 Git입니다.

| Secret | 파일 |
|---|---|
| `monitoring/alertmanager-slack` | `secrets/monitoring/alertmanager-slack.sops.yaml` |
| `monitoring/grafana-admin` | `secrets/monitoring/grafana-admin.sops.yaml` |
| `monitoring/prometheus-host-targets` | `secrets/monitoring/prometheus-host-targets.sops.yaml` |
| `cloudflare/cloudflared-token` | `secrets/cloudflare/cloudflared-token.sops.yaml` |
| `dont-starve-mz/dont-starve-mz-app-secrets` | `secrets/dont-starve-mz/dont-starve-mz-app-secrets.sops.yaml` |
| `dont-starve-mz/dont-starve-mz-crawler-db` | `secrets/dont-starve-mz/dont-starve-mz-crawler-db.sops.yaml` |
| `dont-starve-mz/dont-starve-mz-secrets` | `secrets/dont-starve-mz/dont-starve-mz-secrets.sops.yaml` (`postgres` StatefulSet이 사용) |

### age 키

| 키 | 위치 |
|---|---|
| 공개키 (암호화) | `.sops.yaml` |
| 개인 키 (복호화) | 운영자 PC의 키 파일, `argocd` 네임스페이스의 `sops-age` Secret (`keys.txt`) |

개인 키는 Git에 올리지 않습니다(`.gitignore`의 `*.agekey`). 개인 키를 잃으면 `secrets/`의 암호문을 복구할 수 없으므로 Git 밖에 따로 백업합니다.

### 값 변경

```bash
export SOPS_AGE_KEY_FILE=<age 개인 키 파일>
sops edit secrets/<namespace>/<이름>.sops.yaml
```

저장하면 다시 암호화됩니다. PR을 `main`에 병합하면 `sops-secrets`가 Secret을 갱신합니다. 환경 변수로 Secret을 읽는 Pod는 시작할 때만 값을 읽으므로 재시작합니다(예: `kubectl rollout restart deployment/cloudflared -n cloudflare`).

### 새 Secret 추가

평문은 화면에 출력하거나 파일로 남기지 않고 표준 입력으로 넘겨 암호화합니다.

```bash
kubectl create secret generic <이름> -n <namespace> --from-file=<key>=/dev/stdin \
  --dry-run=client -o yaml \
  | sops encrypt --input-type yaml --output-type yaml \
      --filename-override secrets/<namespace>/<이름>.sops.yaml /dev/stdin \
  > secrets/<namespace>/<이름>.sops.yaml
```

만든 파일의 경로를 `secrets/secret-generator.yaml`의 `files`에 추가해야 KSOPS가 복호화합니다. `secrets/kustomization.yaml`의 `resources`에 넣으면 복호화되지 않은 `ENC[...]` 값이 그대로 적용됩니다.

로컬에서 확인할 때는 Secret 이름만 봅니다.

```bash
kustomize build --enable-alpha-plugins --enable-exec secrets/ | grep -E '^  name:'
```

## 🗄️ 굶지마MZ DB (`postgres`)

`apps/dont-starve-mz/postgres.yaml`이 DB의 StatefulSet, Service, PVC, 초기 스키마 ConfigMap을 선언하고 `dont-starve-mz` Application이 동기화합니다. DB 데이터는 Git에 없으므로 별도로 백업합니다.

- 네 리소스에는 `Prune=false,Delete=false`를 붙였습니다. Git에서 파일이 빠지거나 Application이 삭제되어도 DB와 데이터는 남습니다. 이 설정은 지우지 않습니다.
- StatefulSet의 `spec.template`을 바꾸면 `postgres-0`이 재시작되어 DB가 잠시 끊깁니다.
- self-heal이 켜져 있어 `kubectl`로 직접 바꾼 값은 Git 내용으로 되돌아갑니다.
- `postgres-init`의 SQL은 빈 데이터 디렉터리로 처음 시작할 때만 실행됩니다. 운영 중인 DB의 스키마는 이 파일을 고쳐도 바뀌지 않습니다.

## 🌐 트래픽 흐름

![브라우저에서 Cloudflare Tunnel, Traefik, 앱 Pod로 이어지는 HTTPS 요청 흐름](docs/images/01-traffic-flow.png)

| 단계 | 구간 | 방식 |
|---|---|---|
| 1 | 브라우저 → Cloudflare DNS / Tunnel | HTTPS |
| 2 | Cloudflare → `cloudflared` (Kubernetes) | Tunnel |
| 3 | `cloudflared` → Traefik Service | HTTP (클러스터 내부) |
| 4 | Traefik Ingress `intro.woonapp.com` → `self-introduction` Service | `:8080` |
| 5 | Service → Spring Boot Pod | 클러스터 내부 |

앱 Service는 `ClusterIP`로만 노출됩니다. Tunnel Connector 토큰은 SOPS로 암호화한 `secrets/cloudflare/cloudflared-token.sops.yaml`에 있습니다. Cloudflare Dashboard의 Tunnel 및 Published Application 설정도 이 저장소에서 관리하지 않습니다.

## 🚀 최초 연결 순서

### 1. Argo CD 설치

Argo CD는 홈서버 VM 클러스터에 설치되어 있습니다. 아래는 새 클러스터를 구성할 때 최초 1회 실행하는 설치 절차이며, 비고가용성(single replica) 공식 매니페스트를 버전 `v3.6.1`로 고정합니다.

`argocd/install/`은 공식 `install.yaml`에 두 패치를 겁니다. Argo CD 자신은 Application으로 관리하지 않으므로, 이 폴더를 바꾸면 같은 `kubectl apply`로 직접 적용합니다.

| 패치 | 내용 |
|---|---|
| `repo-server-ksops-patch.yaml` | init container가 `ksops`를 복사하고, `sops-age` Secret을 `/.config/sops/age`에 붙임. kustomize는 Argo CD 내장 버전을 그대로 씀 |
| `argocd-cm-kustomize-patch.yaml` | `kustomize.buildOptions: --enable-alpha-plugins --enable-exec` |

repo-server가 `sops-age` Secret을 마운트하므로 Secret을 먼저 만듭니다. 키 파일은 표준 입력으로 넘깁니다.

```bash
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl create secret generic sops-age -n argocd \
  --from-file=keys.txt=/dev/stdin < <age 개인 키 파일>
kubectl apply --server-side --force-conflicts -k argocd/install
kubectl rollout status deployment/argocd-server -n argocd --timeout=5m
kubectl rollout status deployment/argocd-repo-server -n argocd --timeout=5m
```

Argo CD 서비스는 기본 ClusterIP로 유지합니다. 저장소가 비공개라면 Argo CD에 GitHub read-only 저장소 인증을 별도로 등록해야 합니다.

### `root` Application 등록 (App of Apps)

`root`는 `argocd/apps/`의 Application 정의를 `main`에서 동기화하는 Application입니다. Argo CD 설치 직후 한 번 직접 등록하고(bootstrap), 이후 Application 추가·수정·삭제는 PR로만 합니다. `root.yaml`은 `root`가 동기화하는 경로 밖에 있어 `root`가 자기 자신을 관리하거나 prune하지 않습니다. 기존 Application에는 `resources-finalizer`가 없으므로 YAML을 지워도 배포된 리소스(Calico 등)는 남습니다.

새 클러스터는 등록 시점이 정해진 `calico-network`와 `cloudflared`를 제외한 `root-staged.yaml`로 시작합니다. 제외 문법(`directory.exclude`)과 기본 polling 간격은 Argo CD 공식 문서로 확인하지 않았습니다.

```bash
kubectl apply -f argocd/bootstrap/root-staged.yaml
```

Calico 패치와 확인이 끝났거나 공개 전환 직전이 되면 제외 없는 `root.yaml`을 다시 적용합니다. 두 Application을 한꺼번에 등록하는 시점이면 한 번만 적용하면 됩니다.

```bash
kubectl apply -f argocd/bootstrap/root.yaml
```

이미 Application 네 개를 직접 등록해 둔 클러스터에는 `automated` 없이 먼저 적용해 차이를 확인한 뒤 켭니다. 같은 이름의 Application을 `root`가 인수할 때 OutOfSync가 생기는지는 아직 확인하지 않았습니다.

```bash
sed '/^  syncPolicy:/,$d' argocd/bootstrap/root.yaml | kubectl apply -f -
argocd app diff root
kubectl apply -f argocd/bootstrap/root.yaml
```

### 2. Cloudflare Tunnel 사용

Cloudflare Dashboard의 `Networking → Tunnels`에 원격 관리 Tunnel `homeServer-tunnel`을 생성했습니다. Connector 두 개가 Kubernetes에서 실행 중이며 Cloudflare에 연결된 상태입니다. 토큰은 `cloudflare` 네임스페이스의 `cloudflared-token` Secret에만 저장하고 Git에는 넣지 않습니다. Docker 안내 명령은 로컬에서 실행하지 않습니다.

### 3. Traefik 등록/업데이트 및 실제 내부 주소 확인

Argo CD Application은 공식 Helm chart `42.3.1`을 사용하고, 설정값은 이 저장소의 `infrastructure/traefik/values.yaml`에서 읽습니다. chart 리소스 자체는 Helm chart에서 렌더링되며 이 저장소에는 chart 설정 override만 둡니다. Service는 `ClusterIP`로 유지합니다.

Traefik Application 정의는 `argocd/apps/traefik.yaml`이며 `root`가 동기화합니다. 정의와 `values.yaml` 변경은 `main`에 병합하면 Argo CD가 감지해 동기화합니다.

```bash
kubectl rollout status deployment/traefik -n traefik --timeout=5m
kubectl get ingressclass
kubectl get svc -n traefik
```

### 4. 홈서버의 실제 Traefik 주소 확인

`kubectl`이 설정된 터미널에서 확인합니다. `kubectl`과 kubeconfig는 `home-server2`(PC 2)에 있고, 운영자는 SSH로 접속해 실행합니다. 운영자 PC에서는 클러스터에 직접 닿지 않습니다.

```bash
kubectl get nodes
kubectl get ingressclass
kubectl get svc -A | grep -i traefik
```

IngressClass가 `traefik`인지 확인합니다. Tunnel Published Application의 Service URL에는 조회 결과에 맞춰 다음 형식의 Traefik 내부 주소를 사용합니다.

```text
http://<service-name>.<namespace>.svc.cluster.local:<service-port>
```

예를 들어 Service가 `traefik` 네임스페이스의 `traefik`이고 포트가 80이면 `http://traefik.traefik.svc.cluster.local:80`입니다. 이 예시를 실제 조회 없이 그대로 사용하지 않습니다.

### 5. 토큰을 Kubernetes Secret으로 저장

토큰은 `secrets/cloudflare/cloudflared-token.sops.yaml`에 암호화되어 있고 `sops-secrets` Application이 Secret으로 만듭니다. 토큰을 교체할 때는 `sops edit`로 `token` 값을 바꾸고 PR을 병합한 뒤 Connector Pod를 재시작합니다(「🔐 Secret 관리 (SOPS)」).

```bash
kubectl rollout restart deployment/cloudflared -n cloudflare
```

Kubernetes Secret은 기본적으로 etcd에서 암호화되지 않을 수 있으므로 클러스터의 etcd 암호화와 RBAC 접근 제한을 확인합니다.

### 6. 앱을 Argo CD에 등록

Application 정의는 `argocd/apps/`에 있고 `root`가 동기화합니다. 저장소 변경 사항을 `main`에 반영하면 Connector와 웹 앱 Application이 생깁니다. 재구축 중이라 `root-staged.yaml`로 `cloudflared`를 제외했다면, 공개 전환 직전에 `kubectl`이 설정된 터미널에서 제외를 풉니다(아래 「`root` Application 등록」).

세 Application(Traefik, Connector, 웹 앱)은 자동 동기화됩니다. Git source를 바꾼 Application 정의도 `main`에 병합하면 `root`가 반영하며, Argo CD의 새 저장소 접근 권한은 확인해야 합니다. Connector Deployment는 `cloudflare` 네임스페이스의 Secret을 읽고 `cloudflare/cloudflared:2026.10.7`을 2개 고정 replica로 실행합니다. `/ready` probe가 Cloudflare 연결 상태를 확인하며, 자동 스케일링은 사용하지 않습니다.

### 7. 공개 호스트 연결

Cloudflare Dashboard에서 `Networking → Tunnels → homeServer-tunnel → Routes → Add route → Published application`을 선택합니다. 현재 `intro.woonapp.com` 경로를 생성했고, Cloudflare가 Tunnel 대상 CNAME DNS 레코드를 자동으로 만들었습니다. Cloudflare Dashboard의 Tunnel과 Published Application 설정은 이 저장소가 관리하지 않습니다.

| 항목 | 값 |
| --- | --- |
| Subdomain | `intro` |
| Domain | `woonapp.com` |
| Service type | `HTTP` |
| Service URL | 위에서 확인한 Traefik 내부 Service 주소 |

저장 후 `intro.woonapp.com` DNS 레코드가 만들어졌는지 확인합니다. 자동 생성되지 않았다면 Tunnel UUID를 대상으로 한 Proxied CNAME을 추가합니다. 첫 연결은 `intro.woonapp.com`만 설정하고, 와일드카드 호스트는 별도 검증 후 추가합니다.

## 🛡️ Calico 유선망 주소 탐지 (자동 동기화)

Tigera Operator와 Calico CRD의 최초 설치는 클러스터 bootstrap 단계에서 유지합니다. `infrastructure/calico/wired-network.yaml`은 이미 존재하는 `Installation/default`에서 기존 `firstFound`를 끄고 **노드 IPv4 주소 탐지 방식만** `192.168.10.0/24`로 선언합니다. Argo CD는 server-side apply로 해당 필드를 관리하며 기존 IP pool과 VXLAN 설정은 유지합니다. `metadata.name: default`는 Kubernetes 리소스 이름이고, 파일명은 Git 내 이름입니다.

이 설정은 특정 노드 전용이 아니라 **모든 Calico 노드에 적용**됩니다. 모든 VM 노드는 유선 대역의 주소를 Node InternalIP로 쓰고, Calico 터널(VXLAN)의 끝점도 그 주소입니다. 향후 유선망 주소가 없는 클라우드 Worker를 추가하기 전에 주소 탐지·노드 간 터널 경로를 다시 설계해야 합니다(이슈 #5의 남은 범위).

`bgp: Disabled`도 함께 선언합니다. 필드 소유권이 Argo CD로 넘어갈 때 이 값이 없으면 VXLAN만 쓰는 클러스터에서 BGP가 켜졌습니다(PR #24).

변경을 `main`에 반영하고 실제 노드의 유선 주소·연결·복구 경로를 확인한 뒤에만 Application을 등록합니다. Tigera Operator가 만든 `Installation`은 `firstFound: true`를 소유하므로, 새 CIDR만 server-side apply하면 `firstFound`가 남고 `false`를 선언해도 필드 소유권 충돌이 발생합니다. 그래서 Application을 등록하기 **전에 한 번** 아래 명령으로 두 값을 함께 변경하고 상태를 확인한 뒤 `root`의 `calico.yaml` 제외를 풀어(아래 「`root` Application 등록」) Application을 등록합니다. VM 클러스터는 이 순서로 구성했습니다. 패치하는 순간 네트워크가 바뀔 수 있으므로 복구 경로를 확보해야 합니다.

```bash
kubectl patch installation default --type=merge -p \
  '{"spec":{"calicoNetwork":{"nodeAddressAutodetectionV4":{"firstFound":false,"cidrs":["192.168.10.0/24"]}}}}'
kubectl get installation default -o jsonpath='{.spec.calicoNetwork.nodeAddressAutodetectionV4}'
```

Application 등록 후 `main`의 설정 변경은 자동 반영되고 클러스터에서 수동 수정한 값은 self-heal로 되돌아갑니다. CNI 삭제를 방지하기 위해 자동 prune은 끄고 `Installation/default`에도 prune 방지 옵션을 둡니다. 등록 전에 이미 적용된 값을 Argo CD가 채택했는지 확인하고, Calico 노드 주소·`calico-node` 상태 및 노드 간 Pod 통신을 검증합니다.

문제가 생기면 호스트에서 VM에 접속하는 관리 경로를 이용해 먼저 Argo CD 자동 동기화를 중지한 다음 기존 탐지 방식으로 복원합니다. Application 등록 이전이라면 첫 번째 명령은 생략합니다.

```bash
kubectl -n argocd patch application calico-network --type=merge -p \
  '{"spec":{"syncPolicy":{"automated":null}}}'
kubectl patch installation default --type=merge -p \
  '{"spec":{"calicoNetwork":{"nodeAddressAutodetectionV4":{"firstFound":true,"cidrs":null}}}}'
```

## ✅ 상태 확인

```bash
kubectl get nodes -o wide
kubectl get applications -n argocd
kubectl get pods -n cloudflare
kubectl logs -n cloudflare deployment/cloudflared
kubectl get svc,ingress -n self-introduction
curl -I https://intro.woonapp.com
```

Cloudflare Tunnel을 통한 외부 요청은 Cloudflare에서 HTTPS로 받고, Tunnel 내부에서 Traefik까지는 HTTP로 전달합니다. 앱 경로는 `apps/self-Intruduction/ingress.yaml`에서 선언적으로 관리합니다.

`self-introduction` Application은 Argo CD에서 `Progressing`으로 보일 수 있습니다. Traefik Service가 `ClusterIP`라서 Ingress의 `status.loadBalancer`가 비어 있고, Argo CD의 기본 Ingress 상태 검사가 이를 준비되지 않음으로 보기 때문입니다. Deployment는 모두 Available이고 공개 URL도 정상이므로 그대로 둡니다.

## 📁 저장소 구성

```text
argocd/
├── bootstrap/                    # root 정의. root가 동기화하지 않고 kubectl apply로 직접 적용
│   ├── root.yaml                 # App of Apps root Application (argocd/apps/ 동기화)
│   └── root-staged.yaml          # 재구축용 root (calico·cloudflared 제외)
├── install/                      # Argo CD 설치 (공식 install.yaml + KSOPS 패치). kubectl apply -k로 직접 적용
└── apps/                         # root가 동기화하는 Application 정의
    ├── self-Intruduction.yaml    # 웹 앱 Argo CD Application
    ├── traefik.yaml              # Traefik Helm chart Argo CD Application
    ├── cloudflared.yaml          # Tunnel Connector Argo CD Application
    ├── calico.yaml               # Calico 주소 탐지 Argo CD Application (자동 동기화)
    ├── longhorn.yaml             # Longhorn Helm chart Argo CD Application
    ├── longhorn-storageclass.yaml # DB용 StorageClass Application
    └── sops-secrets.yaml         # secrets/ 의 암호화 Secret Application
secrets/                          # SOPS로 암호화한 Secret (namespace별 폴더) + KSOPS generator
apps/dont-starve-mz/
├── api.yaml, web.yaml             # API·Web
├── cronjob.yaml                  # 크롤러 CronJob
└── postgres.yaml                 # DB (StatefulSet, Service, PVC, 초기 스키마)
apps/self-Intruduction/
├── deployment.yaml               # 웹 앱 Deployment
├── service.yaml                  # 내부 ClusterIP Service
└── ingress.yaml                  # intro.woonapp.com → 웹 앱
infrastructure/
├── cloudflared/
│   ├── kustomization.yaml
│   └── deployment.yaml            # 원격 관리 Tunnel Connector
├── traefik/
│   └── values.yaml                # Traefik Helm chart 설정
├── longhorn/
│   └── values.yaml                # Longhorn Helm chart 설정
├── longhorn-storageclass/
│   └── storageclass-longhorn-db.yaml # StorageClass longhorn-db (복제본 2, Retain)
└── calico/
    ├── kustomization.yaml
    └── wired-network.yaml         # 기존 Installation/default의 유선 주소 탐지
terraform/                         # VM 생성 코드 (libvirt VM 정의, Argo CD 추적 밖)
ansible/                           # VM 노드 준비 Playbook (Argo CD 추적 밖, 자세한 내용은 ansible/README.md)
.github/workflows/                 # Ansible·Terraform 검증과 main PR head 검사
```

### VM 노드 작업 위치

VM 노드 이전(기록은 이슈 #23)은 완료되어 이전 물리 클러스터는 철거되었습니다. 노드를 다시 만들거나 늘릴 때는 디렉터리별로 실행합니다. Pod·Service 대역은 이전 클러스터와 겹치지 않게 별도로 정했습니다.

| 단계 | 위치 | 내용 |
|---|---|---|
| 호스트 브리지, VM 준비, `kubeadm init`/`join` | `ansible/` | Docker Compose Controller에서 실행. 순서와 안전장치는 [ansible/README.md](ansible/README.md) |
| VM 생성 | `terraform/` | libvirt VM 4대 정의. 사용법은 [terraform/README.md](terraform/README.md) |
| Calico | Control Plane VM | 자동화 밖의 수동 설치(Tigera Operator). 이후 `calico-network` Application이 주소 탐지 설정을 관리 |
| 앱·Ingress | 이 저장소의 `argocd/`, `apps/`, `infrastructure/` | `root` Application이 `argocd/apps/`의 Application을 등록 |
| Tunnel Connector | `infrastructure/cloudflared` | 토큰 Secret은 `sops-secrets`가 만든 뒤 `root`의 `cloudflared.yaml` 제외 해제 |

위의 Calico 유선 주소 탐지 설정(`infrastructure/calico/`)은 VM 클러스터에 적용되어 있습니다. 이 클러스터에는 Control Plane이 1대뿐이고 etcd 스냅샷 자동화가 없으므로, Control Plane 장애에 대비한 백업은 아직 수동입니다.

`terraform/`과 `ansible/`는 어떤 Argo CD Application도 추적하지 않으므로 동기화 대상이 아닙니다. Terraform state, `*.tfvars`, 운영 인벤토리는 Git에 올리지 않습니다(`.gitignore`).
