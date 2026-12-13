# Relatório da Tarefa 1 — Carga de Trabalho Básica (Nginx + Self-Healing)

- **Data da execução:** 2026-12-13T11:55:49-03:00
- **Cenário validado:** `ha` (`talos-cluster-ha`)
- **Deployment / Namespace:** `nginx-web` (3 réplicas) em `default`
- **VM alvo da falha forçada:** `talos-worker-1` (`192.168.56.211`)
- **Nó Kubernetes correspondente:** `talos-iwi-e6v` (Control Plane: `false`)
- **Diretório de evidências:** `/home/erley/Documentos/pessoal/SD/tarefa1/logs/ha-20261213-114455`

---

## 1. Métricas de Sistemas Distribuídos Cronometradas

| Métrica | Valor Medido | O que comprova na arquitetura |
|---|---:|---|
| **Self-healing de Pod** (`kubectl delete pod` → `3/3` Running) | `7s` | Reconciliação imediata pelo `ReplicaSetController` mantendo o estado desejado. |
| **Detecção de falha do Nó VM** (`poweroff` → `NotReady`) | `47s` | Monitoramento de *heartbeat/lease* pelo `kube-controller-manager` (`node-monitor-grace-period`, ~40s). |
| **Self-healing após `NotReady`** (reagendamento em nós saudáveis) | `305s` (Total: `352s`, Reagendado: `Sim`) | Governado pela *toleration* `node.kubernetes.io/unreachable` (evita migração prematura em falhas breves). |
| **Boot e saúde do Talos + `kubelet`** (`startvm` → `Running/OK`) | `290s` | Leveza e imutabilidade do SO Talos Linux subindo serviços em cadeia (`network` → `cri` → `kubelet`). |
| **Retorno do Nó ao cluster** (`startvm` → `Ready`) | `290s` | Re-registro do `kubelet` junto ao `kube-apiserver` e reativação da rede CNI. |
| **Recuperação da aplicação** (`startvm` → `3/3` Running) | `290s` | Disponibilidade plena das 3 réplicas após restauração do cenário. |

---

## 2. Análise de Contêineres e Métricas (`talosctl containers` e `talosctl stats`)

### Contêineres Nginx (`--namespace cri`) — Pré-falha (`talos-worker-1`)
```text
NODE             NAMESPACE   ID                                                              IMAGE                                PID   STATUS
192.168.56.211   k8s.io      default/nginx-web-69798ccdb6-rpt89                              registry.k8s.io/pause:3.10.2         553   SANDBOX_READY
192.168.56.211   k8s.io      └─ default/nginx-web-69798ccdb6-rpt89:nginx:6d83ddf22da1        docker.io/library/nginx:alpine       586   CONTAINER_RUNNING
```

### Contêineres Nginx (`--namespace cri`) — Pós-recuperação
```text
NODE             NAMESPACE   ID                                                              IMAGE                                PID   STATUS
192.168.56.212   k8s.io      default/nginx-web-69798ccdb6-5rqpw                              registry.k8s.io/pause:3.10.2         761   SANDBOX_READY
192.168.56.212   k8s.io      └─ default/nginx-web-69798ccdb6-5rqpw:nginx:a2470d242610        docker.io/library/nginx:alpine       789   CONTAINER_RUNNING
```

> **Nota de arquitetura:** No cenário **HA**, após o retorno de `talos-worker-1` ao estado `Ready`, o Kubernetes mantém as réplicas já reagendadas nos Workers sobreviventes (não há rebalanceamento automático de Pods saudáveis), enquanto no **Single-Node** as 3 réplicas retornam com novos `ID` e `PID` no mesmo nó.

### Consumo de CPU e Memória (`talosctl stats --namespace cri`) — Pré-falha
```text
NODE             NAMESPACE   ID                                                              MEMORY(MB)   CPU
192.168.56.211   k8s.io      default/nginx-web-69798ccdb6-rpt89                              0.00         0
192.168.56.211   k8s.io      └─ default/nginx-web-69798ccdb6-rpt89:nginx:6d83ddf22da1        2.81         97982000
```

### Consumo de CPU e Memória (`talosctl stats --namespace cri`) — Pós-recuperação
```text
NODE             NAMESPACE   ID                                                              MEMORY(MB)   CPU
# Worker sobrevivente (talos-worker-2):\n192.168.56.212   k8s.io      default/nginx-web-69798ccdb6-5rqpw                              0.00         0
192.168.56.212   k8s.io      └─ default/nginx-web-69798ccdb6-5rqpw:nginx:a2470d242610        2.65         180961000
```

---

## 3. Estado dos Serviços do Talos (`talosctl service`) Pós-Recuperação

```text
NODE             SERVICE      STATE     HEALTH   LAST CHANGE   LAST EVENT
192.168.56.211   apid         Running   OK       5s ago        Health check successful
192.168.56.211   auditd       Running   OK       8s ago        Health check successful
192.168.56.211   containerd   Running   OK       8s ago        Health check successful
192.168.56.211   cri          Running   OK       4s ago        Health check successful
192.168.56.211   dashboard    Running   ?        -1s ago       Process Process(["/sbin/dashboard"]) started with PID 246
192.168.56.211   kubelet      Running   OK       2s ago        Health check successful
192.168.56.211   machined     Running   OK       8s ago        Health check successful
192.168.56.211   sandboxd     Running   OK       8s ago        Health check successful
192.168.56.211   syslogd      Running   OK       7s ago        Health check successful
192.168.56.211   udevd        Running   OK       -1s ago       Health check successful
```

---

## 4. Análise do Kernel (`talosctl dmesg`) Pós-Recuperação

- **Ocorrências de OOM / Killed process:** `0`
- **Eventos de rede e CNI observados no `dmesg`:**

```text
192.168.56.211: kern:    info: [2026-12-13T14:55:31.728046723Z]: e1000: Intel(R) PRO/1000 Network Driver
192.168.56.211: kern:    info: [2026-12-13T14:55:31.728245378Z]: e1000: Copyright (c) 1999-2006 Intel Corporation.
192.168.56.211: kern:    info: [2026-12-13T14:55:32.48918018Z]: e1000 0000:00:03.0 eth0: (PCI:33MHz:32-bit) 08:00:27:e0:5c:83
192.168.56.211: kern:    info: [2026-12-13T14:55:32.489375384Z]: e1000 0000:00:03.0 eth0: Intel(R) PRO/1000 Network Connection
192.168.56.211: kern:    info: [2026-12-13T14:55:32.978071292Z]: e1000 0000:00:08.0 eth1: (PCI:33MHz:32-bit) 08:00:27:c2:ce:64
192.168.56.211: kern:    info: [2026-12-13T14:55:32.978338836Z]: e1000 0000:00:08.0 eth1: Intel(R) PRO/1000 Network Connection
192.168.56.211: kern:    info: [2026-12-13T14:55:41.396565382Z]: e1000 0000:00:03.0 enp0s3: renamed from eth0
192.168.56.211: kern:    info: [2026-12-13T14:55:41.417741349Z]: e1000 0000:00:08.0 enp0s8: renamed from eth1
192.168.56.211: kern:    info: [2026-12-13T14:55:41.619781426Z]: 8021q: adding VLAN 0 to HW filter on device enp0s3
192.168.56.211: kern:    info: [2026-12-13T14:55:41.625236287Z]: e1000: enp0s3 NIC Link is Up 1000 Mbps Full Duplex, Flow Control: RX
192.168.56.211: user: warning: [2026-12-13T14:55:41.631905631Z]: [talos] link state changed {"component": "controller-runtime", "controller": "network.LinkStatusController", "link": "enp0s3", "up": true}
192.168.56.211: kern:    info: [2026-12-13T14:55:41.636907692Z]: 8021q: adding VLAN 0 to HW filter on device enp0s8
```

---

## 5. Arquivos de Evidências Gerados

- `01_pre_falha/`: `k8s_nodes_pods.log`, `talos_containers_cri.log`, `talos_containers_system.log`, `talos_stats_cri.log`, `talos_service.log`, `talos_memory_processes.log`, `pod_self_healing.log`
- `02_pos_falha/`: `k8s_nodes_pods.log`, `k8s_events.log` e logs/métricas dos nós sobreviventes (`survivor_cp_*`, `survivor_worker_*`)
- `03_pos_recuperacao/`: `k8s_nodes_pods.log`, `k8s_events.log`, `talos_logs_kubelet.log`, `talos_logs_cri.log`, `talos_logs_controller_runtime.log`, `talos_dmesg.log`, `talos_containers_cri.log`, `talos_containers_system.log`, `talos_stats_cri.log`, `talos_service.log`, `talos_memory_processes.log`
