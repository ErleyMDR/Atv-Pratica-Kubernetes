# Relatório da Tarefa 4 — Manutenção, Upgrades e Imutabilidade do SO

- **Data da execução:** 2026-12-12T22:25:26-03:00
- **Cenário:** `ha` (`talos-cluster-ha`)
- **Upgrade Kubernetes (`v1.37.2`):** Já atualizado (v1.37.2)
- **Imagem Talos alvo:** `factory.talos.dev/metal-installer/376567988ad370138ad8b2698212367b8edcb69b5fd68c80be1f2ec7d603b4ba:v1.15.0-rc.0`
- **Diretório de evidências:** `/home/erley/Documentos/pessoal/SD/tarefa4/logs/ha-20261212-221932`

---

## 1. Validação de Zero Downtime (Processo `curl` em Loop)

| Métrica | Resultado |
|---|---|
| **Endpoint monitorado** | `http://192.168.56.201:30080/api` |
| **Total de requisições** | `171` |
| **Respostas `HTTP 200`** | `160` |
| **Falhas** | `11` |
| **Disponibilidade** | `93,57%` |
| **Zero Downtime** | **NAO (11 falha(s) em 171 requisições)** |

### Últimas requisições registradas (`downtime_monitor.log`)
```text
2026-12-12T22:24:55-03:00 | HTTP 200 | 0.004624s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-tjsrx","ip":"10.244.5.31"},"node":{"name": "talos-z8f-e8j","ip":"1
2026-12-12T22:24:57-03:00 | HTTP 200 | 0.004112s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-scn62","ip":"10.244.1.49"},"node":{"name": "talos-xmr-vr2","ip":"1
2026-12-12T22:24:59-03:00 | HTTP 200 | 0.005014s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-tjsrx","ip":"10.244.5.31"},"node":{"name": "talos-z8f-e8j","ip":"1
2026-12-12T22:25:01-03:00 | HTTP 200 | 0.003828s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-scn62","ip":"10.244.1.49"},"node":{"name": "talos-xmr-vr2","ip":"1
2026-12-12T22:25:03-03:00 | HTTP 200 | 0.005329s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-tjsrx","ip":"10.244.5.31"},"node":{"name": "talos-z8f-e8j","ip":"1
2026-12-12T22:25:05-03:00 | HTTP 200 | 0.003895s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-scn62","ip":"10.244.1.49"},"node":{"name": "talos-xmr-vr2","ip":"1
2026-12-12T22:25:07-03:00 | HTTP 200 | 0.003882s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-tjsrx","ip":"10.244.5.31"},"node":{"name": "talos-z8f-e8j","ip":"1
2026-12-12T22:25:09-03:00 | HTTP 200 | 0.003491s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-scn62","ip":"10.244.1.49"},"node":{"name": "talos-xmr-vr2","ip":"1
2026-12-12T22:25:11-03:00 | HTTP 200 | 0.005305s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-tjsrx","ip":"10.244.5.31"},"node":{"name": "talos-z8f-e8j","ip":"1
2026-12-12T22:25:14-03:00 | HTTP 200 | 0.004927s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-scn62","ip":"10.244.1.49"},"node":{"name": "talos-xmr-vr2","ip":"1
2026-12-12T22:25:16-03:00 | HTTP 200 | 0.004885s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-tjsrx","ip":"10.244.5.31"},"node":{"name": "talos-z8f-e8j","ip":"1
2026-12-12T22:25:18-03:00 | HTTP 200 | 0.007783s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-scn62","ip":"10.244.1.49"},"node":{"name": "talos-xmr-vr2","ip":"1
2026-12-12T22:25:20-03:00 | HTTP 200 | 0.005234s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-tjsrx","ip":"10.244.5.31"},"node":{"name": "talos-z8f-e8j","ip":"1
2026-12-12T22:25:22-03:00 | HTTP 200 | 0.002651s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-scn62","ip":"10.244.1.49"},"node":{"name": "talos-xmr-vr2","ip":"1
2026-12-12T22:25:24-03:00 | HTTP 200 | 0.004243s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-tjsrx","ip":"10.244.5.31"},"node":{"name": "talos-z8f-e8j","ip":"1
```

---

## 2. Resultado por Nó (Talos Linux)

| VM | IP | Nó Kubernetes | Talos Antes | Talos Depois | Ação |
|---|---|---|---|---|---|
| `talos-worker-1` | `192.168.56.211` | `talos-84o-cj6` | `v1.14.5` | `v1.15.0-rc.0` | Upgrade concluído |
| `talos-worker-2` | `192.168.56.212` | `talos-xmr-vr2` | `v1.15.0-rc.0` | `v1.15.0-rc.0` | Já na versão alvo |
| `talos-worker-3` | `192.168.56.213` | `talos-z8f-e8j` | `v1.15.0-rc.0` | `v1.15.0-rc.0` | Já na versão alvo |
| `talos-cp-2` | `192.168.56.202` | `talos-o1w-ftw` | `v1.15.0-rc.0` | `v1.15.0-rc.0` | Já na versão alvo |
| `talos-cp-3` | `192.168.56.203` | `talos-xa3-5if` | `v1.14.5` | `v1.15.0-rc.0` | Upgrade concluído |
| `talos-cp-1` | `192.168.56.201` | `talos-deq-4wg` | `v1.14.5` | `v1.15.0-rc.0` | Upgrade concluído |

---

## 3. Estado Final dos Nós (`kubectl get nodes -o wide`)

```text
NAME            STATUS   ROLES           AGE   VERSION   INTERNAL-IP      EXTERNAL-IP   OS-IMAGE               KERNEL-VERSION        CONTAINER-RUNTIME
talos-84o-cj6   Ready    <none>          28h   v1.37.2   192.168.56.211   <none>        Talos (v1.15.0-rc.0)   7.3.8-talos (amd64)   containerd://2.3.8
talos-deq-4wg   Ready    control-plane   28h   v1.37.2   192.168.56.201   <none>        Talos (v1.15.0-rc.0)   7.3.8-talos (amd64)   containerd://2.3.8
talos-o1w-ftw   Ready    control-plane   28h   v1.37.2   192.168.56.202   <none>        Talos (v1.15.0-rc.0)   7.3.8-talos (amd64)   containerd://2.3.8
talos-xa3-5if   Ready    control-plane   28h   v1.37.2   192.168.56.203   <none>        Talos (v1.15.0-rc.0)   7.3.8-talos (amd64)   containerd://2.3.8
talos-xmr-vr2   Ready    <none>          28h   v1.37.2   192.168.56.212   <none>        Talos (v1.15.0-rc.0)   7.3.8-talos (amd64)   containerd://2.3.8
talos-z8f-e8j   Ready    <none>          28h   v1.37.2   192.168.56.213   <none>        Talos (v1.15.0-rc.0)   7.3.8-talos (amd64)   containerd://2.3.8
```
