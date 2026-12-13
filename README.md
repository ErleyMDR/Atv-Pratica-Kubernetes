# Trabalho Prático de Sistemas Distribuídos (2026.2) — Kubernetes com Talos Linux

Automação e roteiro prático para criação, inicialização e experimentação de clusters **Kubernetes** rodando sobre **Talos Linux** no **VirtualBox**, contemplando os cenários **Single-Node** e **High Availability (HA)**.

---

## Sumário

- [1. Estrutura do Repositório](#1-estrutura-do-repositório)
- [2. Pré-requisitos e Setup do Ambiente (Host Ubuntu/Linux)](#2-pré-requisitos-e-setup-do-ambiente-host-ubuntulinux)
- [3. Arquitetura dos Cenários](#3-arquitetura-dos-cenários)
- [4. Passo a Passo — Tarefa 0: Setup e Inicialização do Cluster](#4-passo-a-passo--tarefa-0-setup-e-inicialização-do-cluster)
- [5. Passo a Passo — Tarefa 1: Deployment Nginx, Falha de VM e Métricas](#5-passo-a-passo--tarefa-1-deployment-nginx-falha-de-vm-e-métricas)
- [6. Passo a Passo — Tarefa 2: Configurações, Segredos e Persistência de Dados](#6-passo-a-passo--tarefa-2-configurações-segredos-e-persistência-de-dados)
- [7. Passo a Passo — Tarefa 3: Redes, Serviços e Ingress](#7-passo-a-passo--tarefa-3-redes-serviços-e-ingress)
- [8. Passo a Passo — Tarefa 4: Manutenção, Upgrades e Imutabilidade do SO](#8-passo-a-passo--tarefa-4-manutenção-upgrades-e-imutabilidade-do-so)
- [9. Diagnóstico e Solução de Problemas](#9-diagnóstico-e-solução-de-problemas)

---

## 1. Estrutura do Repositório

```text
.
├── common.sh                              # Topologia, rede e helpers compartilhados entre todas as tarefas
├── setup.sh                               # Criação e provisionamento das VMs e do cluster Talos/Kubernetes
├── start.sh                               # Validação de existência e inicialização/parada dos cenários
├── tarefa1/
│   ├── common_tarefa.sh                   # Wrapper compatível usando common.sh
│   ├── nginx-deployment.yaml              # Manifesto base do Deployment Nginx (probes e TopologySpread)
│   ├── setup_tarefa.sh                    # Implanta e escala o Deployment nginx-web para 3 réplicas
│   └── exec_tarefa.sh                     # Simula falha de VM, coleta logs/métricas e restaura o cenário
├── tarefa2/
│   ├── setup_tarefa.sh                    # Configura local-path-storage, ConfigMap/Secret, PVC e Postgres
│   ├── exec_tarefa.sh                     # Valida recursos, roda scripts SQL, deleta Pod e valida persistência
│   ├── storage/
│   │   └── kustomization.yaml             # Kustomize do Rancher local-path-provisioner adaptado ao Talos
│   └── postgres/
│       ├── postgres-config-secret.yaml    # ConfigMap e Secret injetados no PostgreSQL
│       ├── postgres-deployment.yaml       # PVC (1Gi) e Deployment do PostgreSQL 16 Alpine
│       └── sql/
│           ├── 01_create_tables.sql       # Criação das tabelas (cadeira, trabalho, tarefa)
│           ├── 02_insert_into_tables.sql  # Carga inicial idempotente com dados do trabalho
│           └── 03_alter_table_trabalho.sql# Evolução de schema idempotente (coluna data_entrega)
├── tarefa3/
│   ├── apps-clusterip.yaml                # Deployments app-web/app-api (Downward API + VM map) e ClusterIPs
│   ├── apps-ingress.yaml                  # Regras Ingress (/web e /api) usando IngressClass traefik
│   ├── discover.sh                        # Inspeciona Flannel/kube-proxy/talosctl links/routes e gera .md
│   ├── setup_tarefa.sh                    # Instala Traefik via Helm (NodePort) e aplica apps + Ingress
│   └── exec_tarefa.sh                     # Menu interativo para testar load balancing por sufixo de IP
└── tarefa4/
    ├── setup_tarefa.sh                    # Inventário de versões, dry-run K8s e ordem segura de upgrade
    └── exec_tarefa.sh                     # Upgrade K8s, rolling upgrade Talos, rollback e monitor 0 downtime
```

---

## 2. Pré-requisitos e Setup do Ambiente (Host Ubuntu/Linux)

Antes de executar os scripts, instale no computador físico (**Host Ubuntu**) as ferramentas administrativas e o hypervisor. Certifique-se também de que a virtualização por hardware (**Intel VT-x** ou **AMD-V**) está habilitada na BIOS/UEFI.

### 2.1. Utilitários básicos (`curl` e `nc`)

Os scripts usam `curl` (para baixar a ISO do Talos) e `nc` / `netcat` (para testar as portas `50000` e `6443`):

```bash
sudo apt update
sudo apt install -y curl netcat-openbsd
```

### 2.2. Instalação do VirtualBox

Você pode instalar via repositório do Ubuntu ou baixar o pacote `.deb` oficial em [virtualbox.org/wiki/Linux_Downloads](https://www.virtualbox.org/wiki/Linux_Downloads):

```bash
sudo apt update
sudo apt install -y virtualbox
```

Verifique a instalação:

```bash
VBoxManage --version
```

> **Observação:** caso ocorram erros de módulo do kernel (`vboxdrv`), garanta que os headers do kernel estão instalados (`sudo apt install -y linux-headers-$(uname -r) virtualbox-dkms`) ou que o Secure Boot não esteja bloqueando módulos não assinados.

### 2.3. Instalação do `talosctl`

O `talosctl` administra o sistema operacional imutável Talos Linux via API (porta `50000`). Utilize uma versão compatível com a ISO do Talos (por padrão os scripts usam a mesma versão do cliente instalado, ex.: `v1.14.5`).

Consulte a última release em [github.com/siderolabs/talos/releases](https://github.com/siderolabs/talos/releases) e instale o binário `linux-amd64`:

```bash
TALOS_VERSION=v1.14.5
curl -fsSLo talosctl "https://github.com/siderolabs/talos/releases/download/${TALOS_VERSION}/talosctl-linux-amd64"
sudo install -m 0755 talosctl /usr/local/bin/talosctl
rm -f talosctl
```

Verifique a instalação:

```bash
talosctl version --client
```

### 2.4. Instalação do `kubectl`

O `kubectl` é a CLI oficial para gerenciar os recursos do cluster Kubernetes (porta `6443`). Consulte também a [documentação oficial do Kubernetes](https://kubernetes.io/docs/tasks/tools/install-kubectl-linux/):

```bash
curl -LO "https://dl.k8s.io/release/$(curl -L -s https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl"
# (Opcional) Validar checksum SHA-256:
# curl -LO "https://dl.k8s.io/release/$(curl -L -s https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl.sha256"
# echo "$(cat kubectl.sha256)  kubectl" | sha256sum --check

sudo install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl
rm -f kubectl kubectl.sha256
```

Verifique a instalação:

```bash
kubectl version --client
```

### 2.5. Instalação do `helm`

O **Helm** (v3) é o gerenciador de pacotes do Kubernetes utilizado na **Tarefa 3** para instalar o Ingress Controller (**Traefik**). Consulte também a [documentação oficial do Helm](https://helm.sh/docs/intro/install/):

```bash
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
```

Verifique a instalação:

```bash
helm version
```

### 2.6. ISO do Talos Linux (`metal-amd64.iso`)

Não é obrigatório baixar a ISO manualmente antes: o script [setup.sh](file:///home/erley/Documentos/pessoal/SD/setup.sh) verifica `${HOME}/talos-vbox/metal-amd64.iso` e faz o download automático da versão correspondente ao seu `talosctl`. Se você já tiver uma ISO local, basta passá-la com `--iso /caminho/para/metal-amd64.iso`.

---

## 3. Arquitetura dos Cenários

Os scripts isolam as VMs, faixas de IP e arquivos de configuração (`talosconfig` e `kubeconfig`) entre os dois cenários para permitir alternar sem conflitos:

| Característica | Cenário `single` (Padrão) | Cenário `ha` (Alta Disponibilidade) |
|---|---|---|
| **Control Planes** | 1 VM (`talos-controlplane` — acumula Worker) | 3 VMs (`talos-cp-1`, `talos-cp-2`, `talos-cp-3`) |
| **Workers** | — | 3 VMs (`talos-worker-1`, `talos-worker-2`, `talos-worker-3`) |
| **Recursos por VM** | 4096 MB RAM, 2 vCPUs, 30 GB disco | CP: 1900 MB, 2 vCPUs, 20 GB · Worker: 1024 MB, 1 vCPU, 40 GB |
| **IPs Host-only (`vboxnet0`)** | `192.168.56.101` | CPs: `192.168.56.201–203` · Workers: `192.168.56.211–213` |
| **Endpoint API Kubernetes** | `https://192.168.56.101:6443` | `https://192.168.56.201:6443` |
| **Diretório de configuração** | `~/talos-cluster` | `~/talos-cluster-ha` |
| **Taint do Control Plane** | Removido automaticamente | Mantido por padrão (opcional via `--remove-taint`) |

### Rede VirtualBox e patches automáticos

Cada VM utiliza duas interfaces de rede com controlador `82540EM`:
- **Adaptador 1 (`NAT`):** acesso à internet para download das imagens de contêiner e do instalador Talos.
- **Adaptador 2 (`Host-only`, `vboxnet0`):** rede privada `192.168.56.0/24` entre o Host Ubuntu e as VMs com reserva de IP fixo no servidor DHCP do VirtualBox.

Ao gerar as configurações (`talosctl gen config`), [setup.sh](file:///home/erley/Documentos/pessoal/SD/setup.sh) injeta automaticamente patches para que `etcd` (`advertisedSubnets`), `kubelet` (`KubeNodeConfig.nodeIP.validSubnets`) e Flannel CNI (`--iface-can-reach=192.168.56.1`) utilizem a interface Host-only em vez do IP isolado do NAT (`10.0.2.15`).

---

## 4. Passo a Passo — Tarefa 0: Setup e Inicialização do Cluster

A criação ([setup.sh](file:///home/erley/Documentos/pessoal/SD/setup.sh)) e a inicialização ([start.sh](file:///home/erley/Documentos/pessoal/SD/start.sh)) são separadas em scripts distintos:
- **`start.sh`** valida se todas as VMs e configurações (`controlplane.yaml`, `worker.yaml`, `talosconfig`, `kubeconfig`) já existem. Se algo estiver faltando, aciona `setup.sh` automaticamente; se já existir, apenas liga as VMs e valida a saúde do cluster.
- **`setup.sh`** cria a rede `vboxnet0`/DHCP, baixa a ISO (se necessário), cria as VMs, gera e aplica as configurações, executa `talosctl bootstrap`, baixa o `kubeconfig`, valida nós/Pods e ajusta o taint.

### 4.1. Inicializar o cenário Single-Node

```bash
# Cria (na 1ª execução) ou apenas inicia e valida (nas próximas execuções)
./start.sh
```

### 4.2. Inicializar o cenário High Availability (HA)

```bash
# Se já tiver usado o Single-Node antes e quiser liberar RAM/CPU:
./start.sh --mode single --stop

# Cria (na 1ª execução) ou inicia e valida as 6 VMs do cenário HA
./start.sh --mode ha
```

### 4.3. Comandos úteis de gerenciamento dos cenários

```bash
# Apenas verificar se VMs e arquivos de configuração já existem (sem criar/iniciar)
./start.sh --check
./start.sh --mode ha --check

# Iniciar pulando 'talosctl health' (mais rápido após o primeiro setup)
./start.sh --mode ha --skip-health

# Desligar as VMs de um cenário preservando discos e configurações
./start.sh --mode ha --stop

# Executar setup manualmente desligando as VMs ao concluir
./setup.sh --mode single --stop-after

# Remover completamente as VMs de um cenário
./setup.sh --mode single --destroy
./setup.sh --mode ha --destroy
```

### 4.4. Configurar o terminal para uso manual de `talosctl` e `kubectl`

Para executar comandos diretamente no seu shell atual, exporte as variáveis do cenário ativo:

```bash
# Para Single-Node:
export TALOSCONFIG=~/talos-cluster/talosconfig
export KUBECONFIG=~/talos-cluster/kubeconfig

# Para HA:
export TALOSCONFIG=~/talos-cluster-ha/talosconfig
export KUBECONFIG=~/talos-cluster-ha/kubeconfig
```

Validação esperada da Tarefa 0:

```bash
kubectl get nodes -o wide
kubectl get pods -A
talosctl health
```

---

## 5. Passo a Passo — Tarefa 1: Deployment Nginx, Falha de VM e Métricas

Os scripts da Tarefa 1 ficam em `tarefa1/` e detectam automaticamente qual cenário (`single` ou `ha`) está ativo no VirtualBox (ou aceitam `-m single` / `-m ha`).

### 5.1. Garantir que o cluster está em execução

```bash
./start.sh          # ou: ./start.sh --mode ha
```

> **Importante no modo HA:** garanta que todos os Workers estejam ligados (`./start.sh --mode ha`) para que, ao simular a queda de um Worker, existam outros Workers `Ready` disponíveis para o reagendamento automático dos Pods.

### 5.2. Implantar o Nginx e escalar para 3 réplicas (`setup_tarefa.sh`)

```bash
./tarefa1/setup_tarefa.sh
```

O script [setup_tarefa.sh](file:///home/erley/Documentos/pessoal/SD/tarefa1/setup_tarefa.sh) aplica [nginx-deployment.yaml](file:///home/erley/Documentos/pessoal/SD/tarefa1/nginx-deployment.yaml), escala `nginx-web` para `3` réplicas via `kubectl scale` e aguarda o rollout ficar `3/3 Ready`.

Opções úteis:
- `--fast-eviction`: reduz `tolerationSeconds` (`not-ready` e `unreachable`) para `15s` em vez dos `300s` padrão do Kubernetes — útil para demonstrações rápidas em apresentação.
- `--replicas <N>` / `-n <namespace>`: ajusta réplicas ou namespace.
- `--cleanup`: remove o Deployment `nginx-web`.

### 5.3. Executar a simulação de falha, coleta e restauração (`exec_tarefa.sh`)

```bash
./tarefa1/exec_tarefa.sh
```

O script [exec_tarefa.sh](file:///home/erley/Documentos/pessoal/SD/tarefa1/exec_tarefa.sh) executa automaticamente todo o roteiro da Tarefa 1:
1. **Validação:** identifica o cenário (`single` ou `ha`) e verifica se `nginx-web` está `3/3 Ready`.
2. **Baseline (`01_pre_falha/`):** executa micro-teste de self-healing em nível de Pod (`kubectl delete pod`) e salva estado inicial de `kubectl`, `talosctl containers`, `talosctl stats`, `talosctl service` e `talosctl memory`.
3. **Falha forçada (`02_pos_falha/`):** identifica uma VM que possui Pods do `nginx-web` (priorizando um Worker no modo HA) e executa `VBoxManage controlvm <VM> poweroff`.
   - Em **HA:** cronometra a detecção `NotReady` (~40s) e o reagendamento dos Pods nos Workers sobreviventes (até ~300s padrão, ou ~15s com `--fast-eviction`), salvando eventos e logs dos nós sobreviventes.
   - Em **Single-Node:** registra a indisponibilidade esperada das portas `50000`/`6443` enquanto a única VM está desligada.
4. **Restauração e pós-recuperação (`03_pos_recuperacao/`):** religa a VM derrubada (`VBoxManage startvm`), cronometra a subida do Talos + `kubelet` (`Running/OK`), o retorno do nó para `Ready` e das `3/3` réplicas, e coleta `talosctl logs` (`kubelet`, `cri`, `controller-runtime`), `talosctl dmesg`, `talosctl containers`, `talosctl stats`, `talosctl service` e `talosctl memory`.
5. **Relatório consolidado:** gera `tarefa1/logs/<modo>-<timestamp>/resumo_metricas.md`.

Opções úteis de `exec_tarefa.sh`:
- `--target-vm <nome>`: escolhe manualmente qual VM desligar.
- `--skip-pod-test`: pula o teste inicial de `kubectl delete pod`.
- `--eviction-timeout <seg>`: altera o timeout de reagendamento em HA (padrão: `420`).
- `--gui` / `--headless`: define como a VM será religada ao final.

### 5.4. Como analisar os resultados gerados

Abra o relatório gerado em `tarefa1/logs/<modo>-<timestamp>/resumo_metricas.md` e confira as evidências:
- **Tempos cronometrados:** compare o self-healing imediato de Pod (~segundos via `ReplicaSetController`), a detecção de nó `NotReady` (~40s via `node-monitor-grace-period`), a eviction/reagendamento em HA e o tempo de boot/recuperação do Talos Linux.
- **`talosctl containers --namespace cri`:** compare `ID` e `PID` antes e depois da falha para comprovar a recriação dos contêineres.
- **`talosctl stats --namespace cri`:** observe o consumo de CPU e memória real dos contêineres `nginx` frente aos componentes do sistema (`kubelet`, `etcd`, `kube-apiserver`).
- **`talosctl service`:** inspecione a coluna `EVENTS` de `kubelet` e `cri` para acompanhar a inicialização por dependências no Talos.
- **`talosctl dmesg` e `talosctl logs`:** verifique a inicialização das interfaces (`enp0s3`, `enp0s8`, `flannel.1`, `cni0`), reconciliação do `kubelet`/`cri` e ausência de eventos `Out of memory` (`oom-killer`).

---

## 6. Passo a Passo — Tarefa 2: Configurações, Segredos e Persistência de Dados

Os scripts da Tarefa 2 ficam em `tarefa2/` e automatizam o provisionamento de armazenamento local persistente no Talos Linux, injeção de `ConfigMap`/`Secret` no **PostgreSQL 16 Alpine**, execução dos scripts SQL e comprovação de persistência após exclusão do Pod.

### 6.1. Provisionar Storage, ConfigMap/Secret e PostgreSQL (`tarefa2/setup_tarefa.sh`)

```bash
./tarefa2/setup_tarefa.sh
```

O script [setup_tarefa.sh](file:///home/erley/Documentos/pessoal/SD/tarefa2/setup_tarefa.sh) é **idempotente** (verifica a existência de cada componente antes de aplicar) e executa:
1. **Driver de armazenamento ([kustomization.yaml](file:///home/erley/Documentos/pessoal/SD/tarefa2/storage/kustomization.yaml)):** instala o Rancher `local-path-provisioner` adaptado ao Talos Linux (armazenando volumes na partição gravável `/var/local-path-provisioner` e marcando o namespace `local-path-storage` com `pod-security.kubernetes.io/enforce: privileged`) e cria a `StorageClass` `local-path` como padrão.
2. **Configurações e Credenciais ([postgres-config-secret.yaml](file:///home/erley/Documentos/pessoal/SD/tarefa2/postgres/postgres-config-secret.yaml)):** aplica `ConfigMap` (`postgres-config`: `POSTGRES_DB`, `POSTGRES_USER`, `PGDATA`) e `Secret` (`postgres-secret`: `POSTGRES_PASSWORD`).
3. **Banco + PVC ([postgres-deployment.yaml](file:///home/erley/Documentos/pessoal/SD/tarefa2/postgres/postgres-deployment.yaml)):** cria o `PersistentVolumeClaim` (`postgres-pvc`, `1Gi`, `ReadWriteOnce`) e o `Deployment` `postgres-db` com estratégia `Recreate` e `envFrom`, aguardando o PVC ficar `Bound`, `pg_isready` responder e validando as variáveis de ambiente injetadas.

Opções úteis:
- `--force`: reaplica manifestos mesmo se os recursos já existirem.
- `--cleanup` / `--cleanup-all`: remove os recursos do PostgreSQL (ou tudo incluindo `local-path-storage`).

### 6.2. Validar, executar SQL, deletar o Pod e comprovar persistência (`tarefa2/exec_tarefa.sh`)

```bash
./tarefa2/exec_tarefa.sh
```

O script [exec_tarefa.sh](file:///home/erley/Documentos/pessoal/SD/tarefa2/exec_tarefa.sh) realiza:
1. **Validação completa:** confirma que `local-path-storage`, `StorageClass`, `ConfigMap`/`Secret`, `PVC`/`PV` e `postgres-db` estão ativos (acionando `./tarefa2/setup_tarefa.sh` automaticamente se faltar algum recurso, salvo com `--no-setup`).
2. **Execução ordenada dos scripts SQL:** roda em sequência `01_create_tables.sql`, `02_insert_into_tables.sql` e `03_alter_table_trabalho.sql` via `kubectl exec -i deploy/postgres-db -- psql -v ON_ERROR_STOP=1`.
3. **Baseline (`01_pre_delecao/`):** registra recursos Kubernetes, snapshot e hash `SHA-256` das tabelas, `talosctl containers/stats/service --namespace cri` e os arquivos físicos gravados na VM (`talosctl ls /var/local-path-provisioner/...`).
4. **Simulação de exclusão do Pod (`02_pos_delecao/`):** executa `kubectl delete pod` e cronometra o encerramento do Pod antigo, a recriação (`1/1 Running`) e o retorno de `pg_isready`.
5. **Validação de persistência (`03_pos_recriacao/`):** compara as contagens e o hash `SHA-256` dos registros após a recriação do Pod e gera `tarefa2/logs/<modo>-<timestamp>/resumo_metricas.md`.

Opções úteis:
- `--check`: apenas valida a existência de `local-path-storage`, `PV`/`PVC` e `postgres-db`.
- `--reset-db`: executa `DROP TABLE IF EXISTS ... CASCADE` antes de reaplicar os scripts SQL.
- `--no-setup`: falha caso algum recurso pré-requisito esteja ausente em vez de chamar `setup_tarefa.sh`.

---

## 7. Passo a Passo — Tarefa 3: Redes, Serviços e Ingress

Os scripts da Tarefa 3 ficam em `tarefa3/` e demonstram a CNI nativa do Talos (**Flannel**), a instalação de um Ingress Controller (**Traefik**) via **Helm** e o roteamento HTTP baseado em caminhos (`/api` e `/web`) com balanceamento de carga entre réplicas.

### 7.1. Inspecionar a CNI nativa (Flannel) no Talos (`tarefa3/discover.sh`)

```bash
./tarefa3/discover.sh
```

O script [discover.sh](file:///home/erley/Documentos/pessoal/SD/tarefa3/discover.sh) executa os comandos de descoberta de rede e gera `tarefa3/logs/<modo>-<timestamp>/descoberta_cni_flannel.md` com as saídas reais e destaques para a apostila:
- `kubectl get ds,pods -n kube-system -l 'k8s-app in (flannel,kube-proxy)' -o wide`
- `kubectl get cm kube-flannel-cfg -n kube-system -o yaml` (rede `10.244.0.0/16` e backend `vxlan` na porta `4789`)
- `kubectl get nodes -o custom-columns=...` (sub-rede `/24` exclusiva por nó)
- `talosctl get links` e `talosctl get routes` (interfaces `cni0`, `flannel.1`, `veth*` e tabela de rotas sem precisar de SSH)

### 7.2. Instalar Traefik via Helm, aplicações e Ingress (`tarefa3/setup_tarefa.sh`)

```bash
./tarefa3/setup_tarefa.sh
```

O script [setup_tarefa.sh](file:///home/erley/Documentos/pessoal/SD/tarefa3/setup_tarefa.sh) é **idempotente** e executa:
1. **Traefik via Helm:** instala a release `traefik` no namespace `traefik` com `service.spec.type=NodePort` nas portas **`30080`** (HTTP) e **`30443`** (HTTPS), aguarda o Pod ficar `Ready` e valida o `Service` e a `IngressClass` `traefik`.
2. **Aplicações `ClusterIP` ([apps-clusterip.yaml](file:///home/erley/Documentos/pessoal/SD/tarefa3/apps-clusterip.yaml)):** implanta `app-web` (2 réplicas, HTML) e `app-api` (2 réplicas, JSON) com seus respectivos Services `ClusterIP` (`app-web-svc` e `app-api-svc`). Cada resposta utiliza a *Downward API* + mapa de IPs para exibir **Pod**, **Node Kubernetes** e **VM do VirtualBox**.
3. **Rotas de Ingress ([apps-ingress.yaml](file:///home/erley/Documentos/pessoal/SD/tarefa3/apps-ingress.yaml)):** mapeia `/web` → `app-web-svc` e `/api` → `app-api-svc` pela `IngressClass` `traefik`, validando com `rollout status`, `get` e `describe`.

Opções úteis:
- `--force`: força `helm upgrade` e reaplicação dos YAMLs.
- `--cleanup` / `--cleanup-all`: remove aplicações/Ingress (ou tudo incluindo a release Helm do Traefik).

### 7.3. Demonstrar Load Balancing e roteamento por sufixo de IP (`tarefa3/exec_tarefa.sh`)

```bash
./tarefa3/exec_tarefa.sh
```

O script [exec_tarefa.sh](file:///home/erley/Documentos/pessoal/SD/tarefa3/exec_tarefa.sh) valida que Traefik, aplicações e Ingress estão prontos (chamando `setup_tarefa.sh` automaticamente se faltar algo) e abre um **menu interativo em loop**:
- Lista os sufixos de IP disponíveis no cenário ativo (`201–203` e `211–213` em `ha`; `101` em `single`).
- Permite enviar requisições únicas ou em rajada para `/api` ou `/web`, testar todos os nós em sequência (comprovando o roteamento `kube-proxy` + Flannel VXLAN) e encerrar com `0`, `q` ou `Ctrl+C`.

---

## 8. Passo a Passo — Tarefa 4: Manutenção, Upgrades e Imutabilidade do SO

Os scripts da Tarefa 4 ficam em `tarefa4/` e automatizam o planejamento e a execução do ciclo de vida dos nós (upgrade do **Kubernetes/`kubelet`** via `talosctl upgrade-k8s` e upgrade imutável A/B do **Talos Linux** via `talosctl upgrade` com `kubectl drain` / `uncordon`), além de validar **0 downtime** por meio de um processo paralelo em `curl`.

### 8.1. Inventário, Dry-Run do Kubernetes e Ordem Segura (`tarefa4/setup_tarefa.sh`)

```bash
./tarefa4/setup_tarefa.sh
```

O script [setup_tarefa.sh](file:///home/erley/Documentos/pessoal/SD/tarefa4/setup_tarefa.sh) realiza:
1. **Inventário de versões:** identifica o cenário (`single` ou `ha`) e lista para cada nó a versão atual do **Kubernetes** (`kubeletVersion`) e do **Talos Linux**, além de detectar quais nós possuem `PersistentVolume` local (`local-path`).
2. **Dry-run do Kubernetes:** executa `talosctl upgrade-k8s --to <versao> --dry-run` (padrão `1.37.2`) para validar compatibilidade e visualizar as imagens/componentes que serão atualizados.
3. **Ordem segura de `drain` e `upgrade`:** ordena automaticamente os nós — **Workers sem PV local** primeiro (mantendo até o PostgreSQL da Tarefa 2 disponível durante o 1º nó) → **Workers com PV local** → **Control Planes secundários** → **Control Plane bootstrap** por último (preservando o quórum do `etcd`), gravando `tarefa4/logs/<modo>-<timestamp>/plano_upgrade.md`.

Opções úteis:
- `--k8s-version <ver>` / `--talos-version <ver>`: define versões alvo (padrão: `1.37.2` e `v1.15.0-rc.0`).
- `--out-file <path>`: caminho alternativo para o plano Markdown.

### 8.2. Executar Upgrade, Rollback e Validação de 0 Downtime (`tarefa4/exec_tarefa.sh`)

```bash
./tarefa4/exec_tarefa.sh
```

O script [exec_tarefa.sh](file:///home/erley/Documentos/pessoal/SD/tarefa4/exec_tarefa.sh) executa:
1. **Monitor de 0 downtime em processo separado:** inicia um processo em background executando `curl` em loop contínuo contra a rota `/api` da Tarefa 3 (gravando `downtime_monitor.log`) para comprovar que as requisições continuam respondendo `HTTP 200` durante a drenagem e o reboot dos nós.
2. **Upgrade do Kubernetes (`talosctl upgrade-k8s`):** caso haja nós abaixo da versão alvo (ou com `--force-k8s`), aplica o upgrade dos componentes do Control Plane e do `kubelet` e verifica as mensagens de saída.
3. **Rolling upgrade imutável do Talos nó a nó:**
   - Executa `kubectl drain <node> --ignore-daemonsets --delete-emptydir-data --force`.
   - Executa `talosctl upgrade --image <imagem> --drain=false --wait` (com suporte à flag `--reset-nat` ou retry interativo resetando a NIC NAT do VirtualBox em caso de timeout de rede).
   - Aguarda o reboot na nova partição A/B, coleta `talosctl version`, `talosctl service kubelet` (`Running/OK`), `talosctl dmesg` e `talosctl logs kubelet`, e devolve o nó ao cluster com `kubectl uncordon`.
   - **Pausa após o 1º nó** (e entre os demais) aguardando confirmação do usuário: `[c]` continuar para o próximo nó, `[r]` executar **rollback** (`drain` → `talosctl rollback` → `uncordon`) ou `[s]` encerrar aqui.
4. **Relatório consolidado:** encerra o monitor de `curl` e gera `tarefa4/logs/<modo>-<timestamp>/resumo_tarefa4.md` com versões antes/depois e estatísticas de disponibilidade (`0 downtime`).

Opções úteis:
- `--reset-nat`: reinicia o link NAT da VM (`setlinkstate1 off/on`) antes de cada `talosctl upgrade`.
- `--rollback <vm|ip>`: executa fluxo direto de rollback (`drain` → `talosctl rollback` → validação → `uncordon`) em um nó específico.
- `--image <ref>`: especifica manualmente a imagem do instalador Talos.
- `--skip-k8s` / `--force-k8s` / `--force-talos`: controla idempotência das etapas.
- `--monitor-url <url>` / `--no-monitor`: ajusta ou desativa o monitor HTTP em background.

---

## 9. Diagnóstico e Solução de Problemas

Comandos rápidos para investigar qualquer anomalia no cluster:

```bash
# Testar conectividade com API do Talos (50000) e Kubernetes (6443)
nc -vz 192.168.56.201 50000   # (use 192.168.56.101 no Single-Node)
nc -vz 192.168.56.201 6443

# Verificar saúde geral e serviços do Talos
talosctl health
talosctl service --nodes 192.168.56.201

# Consultar logs do kubelet e do runtime de contêineres
talosctl logs kubelet --nodes 192.168.56.201 --tail 100
talosctl logs cri --nodes 192.168.56.201 --tail 100

# Verificar endpoint configurado no kubeconfig
kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}{"\n"}'
```

Se um cluster ficar inconsistente durante experimentos e você quiser recriá-lo do zero:

```bash
./setup.sh --mode ha --destroy && rm -rf ~/talos-cluster-ha
./start.sh --mode ha
```

### 9.1. Identificar *underflow* / dessincronização de clock e recuperar uma VM

Em ambientes virtualizados no VirtualBox (principalmente após suspensão do host ou sobrecarga de CPU no cenário HA), uma VM pode sofrer *underflow* ou dessincronização severa no relógio virtual (`TM`/clocksource), causando erros de TLS (`x509: certificate is not yet valid`), perda de *lease* do `kubelet` (`NotReady`), falhas de quórum no `etcd` ou congelamento da VM.

#### Como identificar o problema

1. **Verificar o relógio via `talosctl` (comparando os nós e um servidor NTP):**
   ```bash
   # Compara o horário de um nó específico com NTP (substitua pelo IP da VM)
   talosctl time --nodes 192.168.56.212 --check pool.ntp.org

   # Comparar o horário entre todos os nós do cenário HA
   talosctl time --nodes 192.168.56.201,192.168.56.202,192.168.56.203,192.168.56.211,192.168.56.212,192.168.56.213
   ```
2. **Inspecionar logs de tempo, kernel (`dmesg`) e console da VM:**
   ```bash
   # Verificar saltos de relógio ou erros no controlador de tempo do Talos
   talosctl logs controller-runtime --nodes 192.168.56.212 | grep -iE "time|clock|nts|ntp|jump"

   # Verificar mensagens de clock/TSC/lockup no kernel (caso a API ainda responda)
   talosctl dmesg --nodes 192.168.56.212 | grep -iE "clock|tsc|time|watchdog|lockup"

   # Inspecionar logs do hypervisor VirtualBox (TM / clock drift / underflow)
   grep -iE "TM|clock|underflow|lag|suspend" ~/VirtualBox\ VMs/talos-worker-2/Logs/VBox.log | tail -n 30

   # Capturar tela atual do console da VM (útil em modo headless para ver se travou)
   VBoxManage controlvm talos-worker-2 screenshotpng /tmp/vm_console.png
   ```
3. **Sinais típicos:** `talosctl time` exibindo data muito atrasada/adiantada, timeout na porta `50000`, `kubectl get nodes` marcando o nó como `NotReady` mesmo com a VM listada em `VBoxManage list runningvms`, ou `uptime` congelado na captura de tela do console.

#### Como desligar e religar a VM para tentar recuperá-la

1. *(Opcional, se o nó ainda responder ao Kubernetes no modo HA)* Drene as cargas antes de reiniciar:
   ```bash
   kubectl drain <NOME_DO_NODE_K8S> --ignore-daemonsets --delete-emptydir-data
   ```
2. **Desligar a VM** (tente primeiro via ACPI; se estiver travada por *underflow*/lockup, force com `poweroff`):
   ```bash
   # 1ª tentativa (graciosa via ACPI — aguarde ~15s):
   VBoxManage controlvm <NOME_DA_VM> acpipowerbutton
   sleep 15

   # Confirmar se a VM ainda aparece em execução:
   VBoxManage list runningvms

   # Se continuar travada em runningvms, forçar desligamento imediato:
   VBoxManage controlvm <NOME_DA_VM> poweroff
   ```
3. **Religar a VM** (em modo `headless` ou `gui`):
   ```bash
   VBoxManage startvm <NOME_DA_VM> --type headless
   # (ou use --type gui para acompanhar o boot na janela do VirtualBox)
   ```
4. **Validar a recuperação do relógio, serviços e nó:**
   ```bash
   talosctl time --nodes <IP_DA_VM> --check pool.ntp.org
   talosctl service --nodes <IP_DA_VM>
   kubectl get nodes -o wide

   # Se tiver executado drain no passo 1, libere o nó novamente:
   kubectl uncordon <NOME_DO_NODE_K8S>
   ```

> **Dica:** se várias VMs tiverem sofrido dessincronização após suspender o notebook/PC, reinicie todo o cenário de forma coordenada com:
> ```bash
> ./start.sh --mode ha --stop
> ./start.sh --mode ha
> ```
