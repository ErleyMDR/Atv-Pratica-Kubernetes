# Relatório da Tarefa 2 — Configurações, Segredos e Persistência de Dados

- **Data da execução:** 2026-12-12T14:56:11-03:00
- **Cenário validado:** `ha` (`talos-cluster-ha`)
- **Namespace / Banco:** `default` · `sd_pratica` (usuário `postgres`)
- **StorageClass / PVC / PV:** `local-path` · `postgres-pvc` · `pvc-f4aebb92-04a4-45e4-9766-ff98dff73caf`
- **Caminho persistente na VM:** `/var/local-path-provisioner/pvc-f4aebb92-04a4-45e4-9766-ff98dff73caf_default_postgres-pvc` (nó com `nodeAffinity`: `talos-z8f-e8j`)
- **Diretório de evidências:** `/home/erley/Documentos/pessoal/SD/tarefa2/logs/ha-20261212-145603`

---

## 1. Ciclo de Vida do Pod (Antes vs Depois da Deleção)

| Atributo | Pod Antigo (Pré-deleção) | Pod Recriado (Pós-deleção) |
|---|---|---|
| **Nome do Pod** | `postgres-db-654f6675b6-x4jwh` | `postgres-db-654f6675b6-wl6q5` |
| **UID** | `5e9349df-ca03-47e3-8bda-2af4103be330` | `fb491de2-0f6c-4cbb-b436-0df6728aac96` |
| **IP do Pod** | `10.244.5.15` | `10.244.5.16` |
| **Nó Kubernetes** | `talos-z8f-e8j` | `talos-z8f-e8j` |
| **VM VirtualBox / IP** | `talos-worker-3` (`192.168.56.213`) | `talos-worker-3` (`192.168.56.213`) |

> **Observação de arquitetura:** Mesmo após a exclusão do Pod, o novo Pod foi reagendado no **mesmo nó** (`talos-z8f-e8j`) devido à `nodeAffinity` definida pelo `local-path-provisioner` no `PersistentVolume`, garantindo acesso ao diretório persistente gravado na VM.

---

## 2. Métricas Cronometradas na Recriação do Pod

| Métrica | Valor Medido | Significado |
|---|---:|---|
| **Término do Pod antigo** (`kubectl delete pod`) | `2s` | Encerramento gracioso do PostgreSQL (SIGTERM + desmontagem segura do volume). |
| **Recriação até `1/1 Running`** | `2s` | Reconciliação pelo `ReplicaSetController`, vinculação do mesmo PVC/PV e subida do contêiner. |
| **Disponibilidade do banco (`pg_isready`)** | `2s` | Tempo total desde o `delete pod` até o PostgreSQL aceitar conexões novamente. |

---

## 3. Validação de Persistência dos Dados (SQL + SHA-256)

| Verificação | Resultado |
|---|---|
| **SHA-256 pré-deleção** | `f89b2d27b3801c64564d2c4d08a45d894294ae647d1ff0b3c9773bc593e76e0f` |
| **SHA-256 pós-recriação** | `f89b2d27b3801c64564d2c4d08a45d894294ae647d1ff0b3c9773bc593e76e0f` |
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
                  id                  |                     nome                      |  tipo   | data_entrega |              cadeira_id              
--------------------------------------+-----------------------------------------------+---------+--------------+--------------------------------------
 22222222-2222-2222-2222-222222222222 | Trabalho Prático Sistemas Distribuídos 2026.2 | Prático | 2026-12-13   | 11111111-1111-1111-1111-111111111111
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
NODE             NAMESPACE   ID                                                              IMAGE                                  PID   STATUS
192.168.56.213   k8s.io      default/postgres-db-654f6675b6-x4jwh                            registry.k8s.io/pause:3.10.2           554   SANDBOX_READY
192.168.56.213   k8s.io      └─ default/postgres-db-654f6675b6-x4jwh:postgres:d77276b8ec2c   docker.io/library/postgres:16-alpine   584   CONTAINER_RUNNING
```

### Contêiner PostgreSQL (`--namespace cri`) — Pós-recriação
```text
NODE             NAMESPACE   ID                                                              IMAGE                                  PID    STATUS
192.168.56.213   k8s.io      default/postgres-db-654f6675b6-wl6q5                            registry.k8s.io/pause:3.10.2           1110   SANDBOX_READY
192.168.56.213   k8s.io      └─ default/postgres-db-654f6675b6-wl6q5:postgres:79a1fff0f2ad   docker.io/library/postgres:16-alpine   1144   CONTAINER_RUNNING
```

### Consumo de CPU e Memória (`talosctl stats --namespace cri`) — Pré vs Pós
```text
# Pré-deleção:
NODE             NAMESPACE   ID                                                              MEMORY(MB)   CPU
192.168.56.213   k8s.io      default/postgres-db-654f6675b6-x4jwh                            0.00         0
192.168.56.213   k8s.io      └─ default/postgres-db-654f6675b6-x4jwh:postgres:d77276b8ec2c   55.52        1029588000

# Pós-recriação:
NODE             NAMESPACE   ID                                                              MEMORY(MB)   CPU
192.168.56.213   k8s.io      default/postgres-db-654f6675b6-wl6q5                            0.00         0
192.168.56.213   k8s.io      └─ default/postgres-db-654f6675b6-wl6q5:postgres:79a1fff0f2ad   19.15        469571000
```

---

## 5. Persistência Física na VM (`talosctl ls`)

```text
=== talosctl ls /var/local-path-provisioner (192.168.56.213) — 2026-12-12T14:56:10-03:00 ===
.
pvc-f4aebb92-04a4-45e4-9766-ff98dff73caf_default_postgres-pvc

=== talosctl ls /var/local-path-provisioner/pvc-f4aebb92-04a4-45e4-9766-ff98dff73caf_default_postgres-pvc ===
.
pgdata

=== talosctl ls /var/local-path-provisioner/pvc-f4aebb92-04a4-45e4-9766-ff98dff73caf_default_postgres-pvc/pgdata ===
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
