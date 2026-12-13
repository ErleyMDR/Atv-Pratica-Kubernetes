# Relatório da Tarefa 1 — Carga de Trabalho Básica (Nginx + Self-Healing)

- **Data da execução:** 2026-12-11T21:39:34-03:00
- **Cenário validado:** `ha` (`talos-cluster-ha`)
- **Deployment / Namespace:** `nginx-web` (3 réplicas) em `default`
- **VM alvo da falha forçada:** `talos-worker-1` (`192.168.56.211`)
- **Nó Kubernetes correspondente:** `talos-84o-cj6` (Control Plane: `false`)
- **Diretório de evidências:** `/home/erley/Documentos/pessoal/SD/tarefa1/logs/ha-20261211-213301`

---

## 1. Métricas de Sistemas Distribuídos Cronometradas

| Métrica | Valor Medido | O que comprova na arquitetura |
|---|---:|---|
| **Self-healing de Pod** (`kubectl delete pod` → `3/3` Running) | `7s` | Reconciliação imediata pelo `ReplicaSetController` mantendo o estado desejado. |
| **Detecção de falha do Nó VM** (`poweroff` → `NotReady`) | `52s` | Monitoramento de *heartbeat/lease* pelo `kube-controller-manager` (`node-monitor-grace-period`, ~40s). |
| **Self-healing após `NotReady`** (reagendamento em nós saudáveis) | `309s` (Total: `361s`, Reagendado: `Sim`) | Governado pela *toleration* `node.kubernetes.io/unreachable` (evita migração prematura em falhas breves). |
| **Boot e saúde do Talos + `kubelet`** (`startvm` → `Running/OK`) | `22s` | Leveza e imutabilidade do SO Talos Linux subindo serviços em cadeia (`network` → `cri` → `kubelet`). |
| **Retorno do Nó ao cluster** (`startvm` → `Ready`) | `22s` | Re-registro do `kubelet` junto ao `kube-apiserver` e reativação da rede CNI. |
| **Recuperação da aplicação** (`startvm` → `3/3` Running) | `22s` | Disponibilidade plena das 3 réplicas após restauração do cenário. |

---

## 2. Análise de Contêineres e Métricas (`talosctl containers` e `talosctl stats`)

### Contêineres Nginx (`--namespace cri`) — Pré-falha (`talos-worker-1`)
```text
NODE             NAMESPACE   ID                                                              IMAGE                                PID   STATUS
192.168.56.211   k8s.io      default/nginx-web-69798ccdb6-5djh6                              registry.k8s.io/pause:3.10.2         560   SANDBOX_READY
192.168.56.211   k8s.io      └─ default/nginx-web-69798ccdb6-5djh6:nginx:0b32a355038b        docker.io/library/nginx:alpine       648   CONTAINER_RUNNING
```

### Contêineres Nginx (`--namespace cri`) — Pós-recuperação
```text
NODE             NAMESPACE   ID                                                              IMAGE                                PID   STATUS
192.168.56.212   k8s.io      default/nginx-web-69798ccdb6-t27b4                              registry.k8s.io/pause:3.10.2              1494   SANDBOX_READY
192.168.56.212   k8s.io      └─ default/nginx-web-69798ccdb6-t27b4:nginx:10046b2b6a94        docker.io/library/nginx:alpine            1519   CONTAINER_RUNNING
```

> **Nota de arquitetura:** No cenário **HA**, após o retorno de `talos-worker-1` ao estado `Ready`, o Kubernetes mantém as réplicas já reagendadas nos Workers sobreviventes (não há rebalanceamento automático de Pods saudáveis), enquanto no **Single-Node** as 3 réplicas retornam com novos `ID` e `PID` no mesmo nó.

### Consumo de CPU e Memória (`talosctl stats --namespace cri`) — Pré-falha
```text
NODE             NAMESPACE   ID                                                              MEMORY(MB)   CPU
192.168.56.211   k8s.io      default/nginx-web-69798ccdb6-5djh6                              0.00         0
192.168.56.211   k8s.io      └─ default/nginx-web-69798ccdb6-5djh6:nginx:0b32a355038b        5.16         67420000
```

### Consumo de CPU e Memória (`talosctl stats --namespace cri`) — Pós-recuperação
```text
NODE             NAMESPACE   ID                                                              MEMORY(MB)   CPU
# Worker sobrevivente (talos-worker-2):\n192.168.56.212   k8s.io      default/nginx-web-69798ccdb6-t27b4                              0.00         0
192.168.56.212   k8s.io      └─ default/nginx-web-69798ccdb6-t27b4:nginx:10046b2b6a94        5.01         120227000
```

---

## 3. Estado dos Serviços do Talos (`talosctl service`) Pós-Recuperação

```text
NODE             SERVICE      STATE     HEALTH   LAST CHANGE   LAST EVENT
192.168.56.211   apid         Running   OK       3s ago        Health check successful
192.168.56.211   auditd       Running   OK       7s ago        Health check successful
192.168.56.211   containerd   Running   OK       7s ago        Health check successful
192.168.56.211   cri          Running   OK       3s ago        Health check successful
192.168.56.211   dashboard    Running   ?        -2s ago       Process Process(["/sbin/dashboard"]) started with PID 244
192.168.56.211   kubelet      Running   OK       1s ago        Health check successful
192.168.56.211   machined     Running   OK       7s ago        Health check successful
192.168.56.211   sandboxd     Running   OK       7s ago        Health check successful
192.168.56.211   syslogd      Running   OK       6s ago        Health check successful
192.168.56.211   udevd        Running   OK       -2s ago       Health check successful
```

---

## 4. Análise do Kernel (`talosctl dmesg`) Pós-Recuperação

- **Ocorrências de OOM / Killed process:** `0`
- **Eventos de rede e CNI observados no `dmesg`:**

```text
192.168.56.211: kern:    info: [2026-12-12T00:39:19.438084714Z]: e1000: Intel(R) PRO/1000 Network Driver
192.168.56.211: kern:    info: [2026-12-12T00:39:19.438249516Z]: e1000: Copyright (c) 1999-2006 Intel Corporation.
192.168.56.211: kern:    info: [2026-12-12T00:39:19.949775482Z]: e1000 0000:00:03.0 eth0: (PCI:33MHz:32-bit) 08:00:27:f8:e2:96
192.168.56.211: kern:    info: [2026-12-12T00:39:19.94989477Z]: e1000 0000:00:03.0 eth0: Intel(R) PRO/1000 Network Connection
192.168.56.211: kern:    info: [2026-12-12T00:39:20.328288879Z]: e1000 0000:00:08.0 eth1: (PCI:33MHz:32-bit) 08:00:27:32:23:b3
192.168.56.211: kern:    info: [2026-12-12T00:39:20.328437216Z]: e1000 0000:00:08.0 eth1: Intel(R) PRO/1000 Network Connection
192.168.56.211: kern:    info: [2026-12-12T00:39:29.019285936Z]: e1000 0000:00:03.0 enp0s3: renamed from eth0
192.168.56.211: kern:    info: [2026-12-12T00:39:29.027855654Z]: e1000 0000:00:08.0 enp0s8: renamed from eth1
192.168.56.211: kern:    info: [2026-12-12T00:39:29.171107639Z]: 8021q: adding VLAN 0 to HW filter on device enp0s3
192.168.56.211: user: warning: [2026-12-12T00:39:29.172896431Z]: [talos] link state changed {"component": "controller-runtime", "controller": "network.LinkStatusController", "link": "enp0s3", "up": true}
192.168.56.211: kern:    info: [2026-12-12T00:39:29.177788262Z]: 8021q: adding VLAN 0 to HW filter on device enp0s8
192.168.56.211: user: warning: [2026-12-12T00:39:29.180927972Z]: [talos] link state changed {"component": "controller-runtime", "controller": "network.LinkStatusController", "link": "enp0s8", "up": true}
```

---

## 5. Arquivos de Evidências Gerados

- `01_pre_falha/`: `k8s_nodes_pods.log`, `talos_containers_cri.log`, `talos_containers_system.log`, `talos_stats_cri.log`, `talos_service.log`, `talos_memory_processes.log`, `pod_self_healing.log`
- `02_pos_falha/`: `k8s_nodes_pods.log`, `k8s_events.log` e logs/métricas dos nós sobreviventes (`survivor_cp_*`, `survivor_worker_*`)
- `03_pos_recuperacao/`: `k8s_nodes_pods.log`, `k8s_events.log`, `talos_logs_kubelet.log`, `talos_logs_cri.log`, `talos_logs_controller_runtime.log`, `talos_dmesg.log`, `talos_containers_cri.log`, `talos_containers_system.log`, `talos_stats_cri.log`, `talos_service.log`, `talos_memory_processes.log`
