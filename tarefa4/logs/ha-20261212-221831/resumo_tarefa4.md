# Relatório da Tarefa 4 — Manutenção, Upgrades e Imutabilidade do SO

- **Data da execução:** 2026-12-12T22:18:57-03:00
- **Cenário:** `ha` (`talos-cluster-ha`)
- **Upgrade Kubernetes (`v1.37.2`):** Pulado (já na versão alvo)
- **Imagem Talos alvo:** `factory.talos.dev/metal-installer/376567988ad370138ad8b2698212367b8edcb69b5fd68c80be1f2ec7d603b4ba:v1.15.0-rc.0`
- **Diretório de evidências:** `/home/erley/Documentos/pessoal/SD/tarefa4/logs/ha-20261212-221831`

---

## 1. Validação de Zero Downtime (Processo `curl` em Loop)

| Métrica | Resultado |
|---|---|
| **Endpoint monitorado** | `http://192.168.56.201:30080/api` |
| **Total de requisições** | `13` |
| **Respostas `HTTP 200`** | `13` |
| **Falhas** | `0` |
| **Disponibilidade** | `100,00%` |
| **Zero Downtime** | **SIM (0 falhas em 13 requisições)** |

### Últimas requisições registradas (`downtime_monitor.log`)
```text
2026-12-12T22:18:31-03:00 | HTTP 200 | 0.004700s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-jnnpp","ip":"10.244.4.34"},"node":{"name": "talos-84o-cj6","ip":"1
2026-12-12T22:18:33-03:00 | HTTP 200 | 0.002330s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-scn62","ip":"10.244.1.49"},"node":{"name": "talos-xmr-vr2","ip":"1
2026-12-12T22:18:35-03:00 | HTTP 200 | 0.002831s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-scn62","ip":"10.244.1.49"},"node":{"name": "talos-xmr-vr2","ip":"1
2026-12-12T22:18:37-03:00 | HTTP 200 | 0.003953s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-tjsrx","ip":"10.244.5.31"},"node":{"name": "talos-z8f-e8j","ip":"1
2026-12-12T22:18:39-03:00 | HTTP 200 | 0.002639s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-scn62","ip":"10.244.1.49"},"node":{"name": "talos-xmr-vr2","ip":"1
2026-12-12T22:18:41-03:00 | HTTP 200 | 0.002184s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-tjsrx","ip":"10.244.5.31"},"node":{"name": "talos-z8f-e8j","ip":"1
2026-12-12T22:18:43-03:00 | HTTP 200 | 0.002467s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-scn62","ip":"10.244.1.49"},"node":{"name": "talos-xmr-vr2","ip":"1
2026-12-12T22:18:45-03:00 | HTTP 200 | 0.004881s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-tjsrx","ip":"10.244.5.31"},"node":{"name": "talos-z8f-e8j","ip":"1
2026-12-12T22:18:47-03:00 | HTTP 200 | 0.005397s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-scn62","ip":"10.244.1.49"},"node":{"name": "talos-xmr-vr2","ip":"1
2026-12-12T22:18:49-03:00 | HTTP 200 | 0.004922s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-tjsrx","ip":"10.244.5.31"},"node":{"name": "talos-z8f-e8j","ip":"1
2026-12-12T22:18:51-03:00 | HTTP 200 | 0.003378s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-scn62","ip":"10.244.1.49"},"node":{"name": "talos-xmr-vr2","ip":"1
2026-12-12T22:18:53-03:00 | HTTP 200 | 0.003023s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-tjsrx","ip":"10.244.5.31"},"node":{"name": "talos-z8f-e8j","ip":"1
2026-12-12T22:18:55-03:00 | HTTP 200 | 0.003574s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-scn62","ip":"10.244.1.49"},"node":{"name": "talos-xmr-vr2","ip":"1
```

---

## 2. Resultado por Nó (Talos Linux)

| VM | IP | Nó Kubernetes | Talos Antes | Talos Depois | Ação |
|---|---|---|---|---|---|
| `talos-worker-1` | `192.168.56.211` | `talos-84o-cj6` | `v1.15.0-rc.0` | `v1.14.5` | Rollback executado |

---

## 3. Estado Final dos Nós (`kubectl get nodes -o wide`)

```text
NAME            STATUS   ROLES           AGE   VERSION   INTERNAL-IP      EXTERNAL-IP   OS-IMAGE               KERNEL-VERSION          CONTAINER-RUNTIME
talos-84o-cj6   Ready    <none>          28h   v1.37.2   192.168.56.211   <none>        Talos (v1.14.5)        6.18.58-talos (amd64)   containerd://2.3.7
talos-deq-4wg   Ready    control-plane   28h   v1.37.2   192.168.56.201   <none>        Talos (v1.14.5)        6.18.58-talos (amd64)   containerd://2.3.7
talos-o1w-ftw   Ready    control-plane   28h   v1.37.2   192.168.56.202   <none>        Talos (v1.15.0-rc.0)   7.3.8-talos (amd64)     containerd://2.3.8
talos-xa3-5if   Ready    control-plane   28h   v1.37.2   192.168.56.203   <none>        Talos (v1.14.5)        6.18.58-talos (amd64)   containerd://2.3.7
talos-xmr-vr2   Ready    <none>          28h   v1.37.2   192.168.56.212   <none>        Talos (v1.15.0-rc.0)   7.3.8-talos (amd64)     containerd://2.3.8
talos-z8f-e8j   Ready    <none>          28h   v1.37.2   192.168.56.213   <none>        Talos (v1.15.0-rc.0)   7.3.8-talos (amd64)     containerd://2.3.8
```
