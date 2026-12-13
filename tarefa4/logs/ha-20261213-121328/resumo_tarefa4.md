# Relatório da Tarefa 4 — Manutenção, Upgrades e Imutabilidade do SO

- **Data da execução:** 2026-12-13T12:24:54-03:00
- **Cenário:** `ha` (`talos-cluster-ha`)
- **Upgrade Kubernetes (`v1.37.2`):** Atualizado para v1.37.2
- **Imagem Talos alvo:** `factory.talos.dev/metal-installer/376567988ad370138ad8b2698212367b8edcb69b5fd68c80be1f2ec7d603b4ba:v1.15.0-rc.0`
- **Diretório de evidências:** `/home/erley/Documentos/pessoal/SD/tarefa4/logs/ha-20261213-121328`

---

## 1. Validação de Zero Downtime (Processo `curl` em Loop)

| Métrica | Resultado |
|---|---|
| **Endpoint monitorado** | `http://192.168.56.201:30080/api` |
| **Total de requisições** | `328` |
| **Respostas `HTTP 200`** | `319` |
| **Falhas** | `9` |
| **Disponibilidade** | `97,26%` |
| **Zero Downtime** | **NAO (9 falha(s) em 328 requisições)** |

### Últimas requisições registradas (`downtime_monitor.log`)
```text
2026-12-13T12:24:20-03:00 | HTTP 200 | 0.127883s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-v2q7r","ip":"10.244.4.5"},"node":{"name": "talos-owq-5zt","ip":"19
2026-12-13T12:24:22-03:00 | HTTP 200 | 0.370340s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-qc5vf","ip":"10.244.5.8"},"node":{"name": "talos-6hm-7r0","ip":"19
2026-12-13T12:24:25-03:00 | HTTP 200 | 0.357301s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-v2q7r","ip":"10.244.4.5"},"node":{"name": "talos-owq-5zt","ip":"19
2026-12-13T12:24:27-03:00 | HTTP 200 | 0.214264s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-qc5vf","ip":"10.244.5.8"},"node":{"name": "talos-6hm-7r0","ip":"19
2026-12-13T12:24:29-03:00 | HTTP 200 | 0.100035s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-v2q7r","ip":"10.244.4.5"},"node":{"name": "talos-owq-5zt","ip":"19
2026-12-13T12:24:31-03:00 | HTTP 200 | 0.204068s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-qc5vf","ip":"10.244.5.8"},"node":{"name": "talos-6hm-7r0","ip":"19
2026-12-13T12:24:34-03:00 | HTTP 200 | 0.197744s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-v2q7r","ip":"10.244.4.5"},"node":{"name": "talos-owq-5zt","ip":"19
2026-12-13T12:24:36-03:00 | HTTP 200 | 0.221157s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-qc5vf","ip":"10.244.5.8"},"node":{"name": "talos-6hm-7r0","ip":"19
2026-12-13T12:24:38-03:00 | HTTP 200 | 0.188184s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-v2q7r","ip":"10.244.4.5"},"node":{"name": "talos-owq-5zt","ip":"19
2026-12-13T12:24:40-03:00 | HTTP 200 | 0.091483s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-qc5vf","ip":"10.244.5.8"},"node":{"name": "talos-6hm-7r0","ip":"19
2026-12-13T12:24:42-03:00 | HTTP 200 | 0.014782s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-v2q7r","ip":"10.244.4.5"},"node":{"name": "talos-owq-5zt","ip":"19
2026-12-13T12:24:44-03:00 | HTTP 200 | 0.280608s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-qc5vf","ip":"10.244.5.8"},"node":{"name": "talos-6hm-7r0","ip":"19
2026-12-13T12:24:47-03:00 | HTTP 200 | 0.468865s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-v2q7r","ip":"10.244.4.5"},"node":{"name": "talos-owq-5zt","ip":"19
2026-12-13T12:24:49-03:00 | HTTP 200 | 0.158508s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-qc5vf","ip":"10.244.5.8"},"node":{"name": "talos-6hm-7r0","ip":"19
2026-12-13T12:24:51-03:00 | HTTP 200 | 0.324379s | {"service":"app-api","pod":{"name":"app-api-f6c4786bd-v2q7r","ip":"10.244.4.5"},"node":{"name": "talos-owq-5zt","ip":"19
```

---

## 2. Resultado por Nó (Talos Linux)

| VM | IP | Nó Kubernetes | Talos Antes | Talos Depois | Ação |
|---|---|---|---|---|---|
| `talos-worker-1` | `192.168.56.211` | `talos-iwi-e6v` | `v1.14.5` | `v1.14.5` | Upgrade + Rollback (v1.14.5 -> v1.15.0-rc.0 -> v1.14.5) (encerrado pelo usuário) |

---

## 3. Estado Final dos Nós (`kubectl get nodes -o wide`)

```text
NAME            STATUS   ROLES           AGE   VERSION   INTERNAL-IP      EXTERNAL-IP   OS-IMAGE          KERNEL-VERSION          CONTAINER-RUNTIME
talos-0if-py8   Ready    control-plane   44m   v1.37.2   192.168.56.202   <none>        Talos (v1.14.5)   6.18.58-talos (amd64)   containerd://2.3.7
talos-161-b9z   Ready    control-plane   44m   v1.37.2   192.168.56.203   <none>        Talos (v1.14.5)   6.18.58-talos (amd64)   containerd://2.3.7
talos-6hm-7r0   Ready    <none>          43m   v1.37.2   192.168.56.212   <none>        Talos (v1.14.5)   6.18.58-talos (amd64)   containerd://2.3.7
talos-8l3-936   Ready    control-plane   44m   v1.37.2   192.168.56.201   <none>        Talos (v1.14.5)   6.18.58-talos (amd64)   containerd://2.3.7
talos-iwi-e6v   Ready    <none>          43m   v1.37.2   192.168.56.211   <none>        Talos (v1.14.5)   6.18.58-talos (amd64)   containerd://2.3.7
talos-owq-5zt   Ready    <none>          43m   v1.37.2   192.168.56.213   <none>        Talos (v1.14.5)   6.18.58-talos (amd64)   containerd://2.3.7
```
