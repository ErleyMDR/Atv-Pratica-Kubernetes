# Relatório da Tarefa 2 — Configurações, Segredos e Persistência de Dados

- **Data da execução:** 2026-12-13T12:08:40-03:00
- **Cenário validado:** `ha` (`talos-cluster-ha`)
- **Namespace / Banco:** `default` · `sd_pratica` (usuário `postgres`)
- **StorageClass / PVC / PV:** `local-path` · `postgres-pvc` · `pvc-050b83c1-0a7d-494e-9f26-961700cab44e`
- **Caminho persistente na VM:** `/var/local-path-provisioner/pvc-050b83c1-0a7d-494e-9f26-961700cab44e_default_postgres-pvc` (nó com `nodeAffinity`: `talos-6hm-7r0`)
- **Diretório de evidências:** `/home/erley/Documentos/pessoal/SD/tarefa2/logs/ha-20261213-120833`

---

## 1. Ciclo de Vida do Pod (Antes vs Depois da Deleção)

| Atributo | Pod Antigo (Pré-deleção) | Pod Recriado (Pós-deleção) |
|---|---|---|
| **Nome do Pod** | `postgres-db-6c9948d948-27bz9` | `postgres-db-6c9948d948-bf7q2` |
| **UID** | `17e346b8-1927-45c2-839f-f9c1ae153dd1` | `e38240e5-13a1-4e65-bcd8-a7c0404b8252` |
| **IP do Pod** | `10.244.5.5` | `10.244.5.6` |
| **Nó Kubernetes** | `talos-6hm-7r0` | `talos-6hm-7r0` |
| **VM VirtualBox / IP** | `talos-worker-2` (`192.168.56.212`) | `talos-worker-2` (`192.168.56.212`) |

> **Observação de arquitetura:** Mesmo após a exclusão do Pod, o novo Pod foi reagendado no **mesmo nó** (`talos-6hm-7r0`) devido à `nodeAffinity` definida pelo `local-path-provisioner` no `PersistentVolume`, garantindo acesso ao diretório persistente gravado na VM.

---

## 2. Métricas Cronometradas na Recriação do Pod

| Métrica | Valor Medido | Significado |
|---|---:|---|
| **Término do Pod antigo** (`kubectl delete pod`) | `<=1s` | Encerramento gracioso do PostgreSQL (SIGTERM + desmontagem segura do volume). |
| **Recriação até `1/1 Running`** | `1s` | Reconciliação pelo `ReplicaSetController`, vinculação do mesmo PVC/PV e subida do contêiner. |
| **Disponibilidade do banco (`pg_isready`)** | `2s` | Tempo total desde o `delete pod` até o PostgreSQL aceitar conexões novamente. |

---

## 3. Validação de Persistência dos Dados (SQL + SHA-256)

| Verificação | Resultado |
|---|---|
| **SHA-256 pré-deleção** | `b2eb545ecd378c31f4da4598e4ac0fff2a3576a99e23a4040ee9aa10a43a124d` |
| **SHA-256 pós-recriação** | `b2eb545ecd378c31f4da4598e4ac0fff2a3576a99e23a4040ee9aa10a43a124d` |
| **Integridade dos dados** | **VALIDADA (100% íntegra)** |

```text
=== Contagem de registros ===
  tabela  | total 
----------+-------
 cadeira  |     1
 tarefa   |     5
 trabalho |     1
(3 rows)


=== Cadeira ===
                  id                  |         nome          | sigla | semestre | ativa 
--------------------------------------+-----------------------+-------+----------+-------
 11111111-1111-1111-1111-111111111111 | Sistemas Distribuídos | SD    | 2026.2   | t
(1 row)


=== Trabalho (incluindo data_entrega) ===
                  id                  |                     nome                      |             tipo             | data_entrega |              cadeira_id              
--------------------------------------+-----------------------------------------------+------------------------------+--------------+--------------------------------------
 22222222-2222-2222-2222-222222222222 | Trabalho Prático Sistemas Distribuídos 2026.2 | Prático / Cluster Kubernetes | 2026-12-13   | 11111111-1111-1111-1111-111111111111
(1 row)


=== Tarefas ===
 numero | concluida |                                 resumo                                 | data_entrega | sigla 
--------+-----------+------------------------------------------------------------------------+--------------+-------
      0 | t         | Fundamentos e Bootstrap (Obrigatório): Control Plane, etcd, API Server | 2026-12-13   | SD
      1 | t         | Carga de Trabalho Básica (aplicação web): Pods, Deployments, ReplicaSe | 2026-12-13   | SD
      2 | f         | Configurações, Segredos e Persistência de Dados: ConfigMaps, Secrets,  | 2026-12-13   | SD
      3 | f         | Redes, Serviços e Ingress: Services (ClusterIP, NodePort), Ingress Con | 2026-12-13   | SD
      4 | f         | Manutenção, Upgrades e Imutabilidade do SO: Ciclo de vida do nó, atual | 2026-12-13   | SD
(5 rows)
```

---

## 4. Contêineres e Métricas Talos (`talosctl containers` e `talosctl stats`)

### Contêiner PostgreSQL (`--namespace cri`) — Pré-deleção
```text
NODE             NAMESPACE   ID                                                              IMAGE                                  PID    STATUS
192.168.56.212   k8s.io      default/postgres-db-6c9948d948-27bz9                            registry.k8s.io/pause:3.10.2           1130   SANDBOX_READY
192.168.56.212   k8s.io      └─ default/postgres-db-6c9948d948-27bz9:postgres:5f7f00a535c4   docker.io/library/postgres:16-alpine   1170   CONTAINER_RUNNING
```

### Contêiner PostgreSQL (`--namespace cri`) — Pós-recriação
```text
NODE             NAMESPACE   ID                                                              IMAGE                                  PID    STATUS
192.168.56.212   k8s.io      default/postgres-db-6c9948d948-bf7q2                            registry.k8s.io/pause:3.10.2           1588   SANDBOX_READY
192.168.56.212   k8s.io      └─ default/postgres-db-6c9948d948-bf7q2:postgres:1beabec719f1   docker.io/library/postgres:16-alpine   1616   CONTAINER_RUNNING
```

### Consumo de CPU e Memória (`talosctl stats --namespace cri`) — Pré vs Pós
```text
# Pré-deleção:
NODE             NAMESPACE   ID                                                              MEMORY(MB)   CPU
192.168.56.212   k8s.io      default/postgres-db-6c9948d948-27bz9                            0.00         0
192.168.56.212   k8s.io      └─ default/postgres-db-6c9948d948-27bz9:postgres:5f7f00a535c4   41.60        2540014000

# Pós-recriação:
NODE             NAMESPACE   ID                                                              MEMORY(MB)   CPU
192.168.56.212   k8s.io      default/postgres-db-6c9948d948-bf7q2                            0.00         0
192.168.56.212   k8s.io      └─ default/postgres-db-6c9948d948-bf7q2:postgres:1beabec719f1   24.29        413671000
```

---

## 5. Persistência Física na VM (`talosctl ls`)

```text
=== talosctl ls /var/local-path-provisioner (192.168.56.212) — 2026-12-13T12:08:39-03:00 ===
.
pvc-050b83c1-0a7d-494e-9f26-961700cab44e_default_postgres-pvc

=== talosctl ls /var/local-path-provisioner/pvc-050b83c1-0a7d-494e-9f26-961700cab44e_default_postgres-pvc ===
.
pgdata

=== talosctl ls /var/local-path-provisioner/pvc-050b83c1-0a7d-494e-9f26-961700cab44e_default_postgres-pvc/pgdata ===
.
PG_VERSION
base
global
pg_commit_ts
pg_dynshmem
pg_hba.conf
pg_ident.conf
pg_logical
pg_multixact
pg_notify
pg_replslot
pg_serial
pg_snapshots
pg_stat
pg_stat_tmp
pg_subtrans
pg_tblspc
pg_twophase
pg_wal
pg_xact
postgresql.auto.conf
postgresql.conf
postmaster.opts
postmaster.pid
```

---

## 6. Arquivos de Evidências Gerados

- `01_pre_delecao/`: `sql_exec.log`, `sql_snapshot.log`, `sql_hash.txt`, `k8s_resources.log`, `talos_containers_cri.log`, `talos_stats_cri.log`, `talos_service.log`, `talos_storage_ls.log`
- `02_pos_delecao/`: `k8s_pods_pvc.log`, `k8s_events.log`
- `03_pos_recriacao/`: `sql_snapshot.log`, `sql_hash.txt`, `k8s_resources.log`, `k8s_events.log`, `talos_containers_cri.log`, `talos_stats_cri.log`, `talos_service.log`, `talos_storage_ls.log`, `talos_logs_kubelet.log`, `talos_logs_cri.log`
