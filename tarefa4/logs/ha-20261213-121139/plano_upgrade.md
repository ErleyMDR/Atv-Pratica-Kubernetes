# Plano de Upgrade e Manutenção — Tarefa 4

- **Data da inspeção:** 2026-12-13T12:13:14-03:00
- **Cenário:** `ha` (`talos-cluster-ha`)
- **Kubernetes alvo:** `v1.37.2` (Upgrade necessário: `true`)
- **Talos Linux alvo:** `v1.15.0-rc.0` (Nós pendentes: `6`)
- **Imagem de upgrade sugerida:** `factory.talos.dev/metal-installer/376567988ad370138ad8b2698212367b8edcb69b5fd68c80be1f2ec7d603b4ba:v1.15.0-rc.0`

---

## 1. Inventário Atual e Ordem Segura de Execução (`drain` + `upgrade`)

> **Critério de ordenação:** Workers sem volume local `local-path` primeiro (mantém zero downtime inclusive do banco Postgres) → Workers com PV local → Control Planes secundários → Control Plane bootstrap por último (mantendo quórum do `etcd`).

| Ordem | VM (Papel) | IP Host-only | Nó Kubernetes | K8s Atual | Talos Atual | PV Local | Ação Planejada |
|---:|---|---|---|---|---|---|---|
| 1 | `talos-worker-1` (`worker`) | `192.168.56.211` | `talos-iwi-e6v` | `v1.37.1` | `v1.14.5` | Nao | Sim (drain -> upgrade) |
| 2 | `talos-worker-3` (`worker`) | `192.168.56.213` | `talos-owq-5zt` | `v1.37.1` | `v1.14.5` | Nao | Sim (drain -> upgrade) |
| 3 | `talos-worker-2` (`worker`) | `192.168.56.212` | `talos-6hm-7r0` | `v1.37.1` | `v1.14.5` | Sim | Sim (drain pausa PV local) |
| 4 | `talos-cp-2` (`control-plane`) | `192.168.56.202` | `talos-0if-py8` | `v1.37.1` | `v1.14.5` | Nao | Sim (drain -> upgrade) |
| 5 | `talos-cp-3` (`control-plane`) | `192.168.56.203` | `talos-161-b9z` | `v1.37.1` | `v1.14.5` | Nao | Sim (drain -> upgrade) |
| 6 | `talos-cp-1` (`control-plane`) | `192.168.56.201` | `talos-8l3-936` | `v1.37.1` | `v1.14.5` | Nao | Sim (drain -> upgrade) |

---

## 2. Resultado do `talosctl upgrade-k8s --dry-run` (Status: OK)

Comando executado:
```bash
talosctl upgrade-k8s --nodes 192.168.56.201 --to 1.37.2 --dry-run
```

Saída:
```text
automatically detected the lowest Kubernetes version 1.37.1
discovered controlplane nodes ["192.168.56.202" "192.168.56.203" "192.168.56.201"]
discovered worker nodes ["192.168.56.212" "192.168.56.211" "192.168.56.213"]
> "192.168.56.202": Talos version 1.14.5 is compatible with Kubernetes version 1.37.2
> "192.168.56.203": Talos version 1.14.5 is compatible with Kubernetes version 1.37.2
> "192.168.56.201": Talos version 1.14.5 is compatible with Kubernetes version 1.37.2
> "192.168.56.212": Talos version 1.14.5 is compatible with Kubernetes version 1.37.2
> "192.168.56.211": Talos version 1.14.5 is compatible with Kubernetes version 1.37.2
> "192.168.56.213": Talos version 1.14.5 is compatible with Kubernetes version 1.37.2
 > "192.168.56.202": pre-pulling registry.k8s.io/kube-apiserver:v1.37.2
 > "192.168.56.203": pre-pulling registry.k8s.io/kube-apiserver:v1.37.2
 > "192.168.56.201": pre-pulling registry.k8s.io/kube-apiserver:v1.37.2
 > "192.168.56.202": pre-pulling registry.k8s.io/kube-controller-manager:v1.37.2
 > "192.168.56.203": pre-pulling registry.k8s.io/kube-controller-manager:v1.37.2
 > "192.168.56.201": pre-pulling registry.k8s.io/kube-controller-manager:v1.37.2
 > "192.168.56.202": pre-pulling registry.k8s.io/kube-scheduler:v1.37.2
 > "192.168.56.203": pre-pulling registry.k8s.io/kube-scheduler:v1.37.2
 > "192.168.56.201": pre-pulling registry.k8s.io/kube-scheduler:v1.37.2
 > "192.168.56.202": pre-pulling ghcr.io/siderolabs/kubelet:v1.37.2
 > "192.168.56.203": pre-pulling ghcr.io/siderolabs/kubelet:v1.37.2
 > "192.168.56.201": pre-pulling ghcr.io/siderolabs/kubelet:v1.37.2
 > "192.168.56.212": pre-pulling ghcr.io/siderolabs/kubelet:v1.37.2
 > "192.168.56.211": pre-pulling ghcr.io/siderolabs/kubelet:v1.37.2
 > "192.168.56.213": pre-pulling ghcr.io/siderolabs/kubelet:v1.37.2
updating "kube-apiserver" to version "1.37.2"
 > "192.168.56.202": starting update
 > update kube-apiserver: 1.37.1 -> 1.37.2
 > skipped in dry-run
 > "192.168.56.203": starting update
 > update kube-apiserver: 1.37.1 -> 1.37.2
 > skipped in dry-run
 > "192.168.56.201": starting update
 > update kube-apiserver: 1.37.1 -> 1.37.2
 > skipped in dry-run
updating "kube-controller-manager" to version "1.37.2"
 > "192.168.56.202": starting update
 > update kube-controller-manager: 1.37.1 -> 1.37.2
 > skipped in dry-run
 > "192.168.56.203": starting update
 > update kube-controller-manager: 1.37.1 -> 1.37.2
 > skipped in dry-run
 > "192.168.56.201": starting update
 > update kube-controller-manager: 1.37.1 -> 1.37.2
 > skipped in dry-run
updating "kube-scheduler" to version "1.37.2"
 > "192.168.56.202": starting update
 > update kube-scheduler: 1.37.1 -> 1.37.2
 > skipped in dry-run
 > "192.168.56.203": starting update
 > update kube-scheduler: 1.37.1 -> 1.37.2
 > skipped in dry-run
 > "192.168.56.201": starting update
 > update kube-scheduler: 1.37.1 -> 1.37.2
 > skipped in dry-run
updating kube-proxy to version "1.37.2"
 > "192.168.56.202": starting update
 > skipped in dry-run
 > "192.168.56.203": starting update
 > skipped in dry-run
 > "192.168.56.201": starting update
 > skipped in dry-run
updating kubelet to version "1.37.2"
 > "192.168.56.202": starting update
 > update kubelet: 1.37.1 -> 1.37.2
 > skipped in dry-run
 > "192.168.56.203": starting update
 > update kubelet: 1.37.1 -> 1.37.2
 > skipped in dry-run
 > "192.168.56.201": starting update
 > update kubelet: 1.37.1 -> 1.37.2
 > skipped in dry-run
 > "192.168.56.212": starting update
 > update kubelet: 1.37.1 -> 1.37.2
 > skipped in dry-run
 > "192.168.56.211": starting update
 > update kubelet: 1.37.1 -> 1.37.2
 > skipped in dry-run
 > "192.168.56.213": starting update
 > update kubelet: 1.37.1 -> 1.37.2
 > skipped in dry-run
updating manifests (dry run)
 < unchanged Secret/kube-system/bootstrap-token-5if416
 < unchanged ClusterRoleBinding/system-bootstrap-approve-node-client-csr
 < unchanged ClusterRoleBinding/system-bootstrap-node-bootstrapper
 < unchanged ClusterRoleBinding/system-bootstrap-node-renewal
 < unchanged ClusterRole/flannel
 < unchanged ClusterRoleBinding/flannel
 < unchanged ServiceAccount/kube-system/flannel
 < unchanged ConfigMap/kube-system/kube-flannel-cfg
 < unchanged DaemonSet/kube-system/kube-flannel
 < unchanged ConfigMap/kube-system/kube-proxy-config-2705c1c54a3ffec7
 < unchanged DaemonSet/kube-system/kube-proxy
 < unchanged ServiceAccount/kube-system/kube-proxy
 < unchanged ClusterRoleBinding/kube-proxy
 < unchanged ServiceAccount/kube-system/coredns
 < unchanged ClusterRole/system:coredns
 < unchanged ClusterRoleBinding/system:coredns
 < unchanged ConfigMap/kube-system/coredns
 < unchanged Deployment/kube-system/coredns
 < unchanged Service/kube-system/kube-dns
 < unchanged ConfigMap/kube-system/kubeconfig-in-cluster
 < unchanged ClusterRoleBinding/system:talos-nodes
 < unchanged ClusterRole/system:talos-nodes
```

---

## 3. Próximo Passo

Execute o script de orquestração (que inicia o monitor de 0 downtime em processo paralelo, atualiza o K8s se necessário e realiza o upgrade do Talos nó a nó com pausa de confirmação após o 1º nó):

```bash
/home/erley/Documentos/pessoal/SD/tarefa4/exec_tarefa.sh --mode ha --k8s-version 1.37.2 --talos-version v1.15.0-rc.0
```
