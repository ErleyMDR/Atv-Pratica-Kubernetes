# Trabalho Prático de Sistemas Distribuídos (2026.2) — Kubernetes com Talos Linux

Automação e roteiro prático para criação, inicialização e experimentação de clusters **Kubernetes** rodando sobre **Talos Linux** no **VirtualBox**, contemplando os cenários **Single-Node** e **High Availability (HA)**.

---

## Sumário

- [1. Estrutura do Repositório](#1-estrutura-do-repositório)
- [2. Pré-requisitos e Setup do Ambiente (Host Ubuntu/Linux)](#2-pré-requisitos-e-setup-do-ambiente-host-ubuntulinux)
- [3. Arquitetura dos Cenários](#3-arquitetura-dos-cenários)
- [4. Passo a Passo — Tarefa 0: Setup e Inicialização do Cluster](#4-passo-a-passo--tarefa-0-setup-e-inicialização-do-cluster)
- [5. Passo a Passo — Tarefa 1: Deployment Nginx, Falha de VM e Métricas](#5-passo-a-passo--tarefa-1-deployment-nginx-falha-de-vm-e-métricas)
- [6. Diagnóstico e Solução de Problemas](#6-diagnóstico-e-solução-de-problemas)

---

## 1. Estrutura do Repositório

```text
.
├── common.sh                  # Configurações de topologia, rede e funções compartilhadas
├── setup.sh                   # Criação e provisionamento das VMs e do cluster Talos/Kubernetes
├── start.sh                   # Validação de existência e inicialização/parada dos cenários
└── tarefa1/
    ├── common_tarefa.sh       # Detecção de cenário e mapeamento Nó K8s <-> VM VirtualBox
    ├── nginx-deployment.yaml  # Manifesto base do Deployment Nginx (probes e TopologySpread)
    ├── setup_tarefa.sh        # Implanta e escala o Deployment nginx-web para 3 réplicas
    └── exec_tarefa.sh         # Simula falha de VM, coleta logs/métricas e restaura o cenário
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
curl -LO "https://dl.k8s.io/release/$(curl -L -s https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl.sha256"
echo "$(cat kubectl.sha256)  kubectl" | sha256sum --check

sudo install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl
rm -f kubectl kubectl.sha256
```

Verifique a instalação:

```bash
kubectl version --client
```

### 2.5. ISO do Talos Linux (`metal-amd64.iso`)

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

## 6. Diagnóstico e Solução de Problemas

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
