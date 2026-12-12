#!/usr/bin/env bash
# ==============================================================================
# Biblioteca compartilhada dos scripts da Tarefa 1
# Reutiliza common.sh da raiz do repositório para mapear cenários (single / ha)
# ==============================================================================

TAREFA1_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${TAREFA1_DIR}/.." && pwd)"

# shellcheck source=../common.sh
source "${REPO_ROOT}/common.sh"

MODE_EXPLICIT="${MODE_EXPLICIT:-false}"

# Detecta automaticamente o cenário ativo (single ou ha) caso --mode não seja informado
detect_or_validate_scenario() {
  if [[ "${MODE_EXPLICIT}" != "true" ]]; then
    local single_running="false"
    local ha_running="false"
    local ha_vms=("talos-cp-1" "talos-cp-2" "talos-cp-3" "talos-worker-1" "talos-worker-2" "talos-worker-3")
    local vm

    if vm_is_running "${SINGLE_VM_NAME}"; then
      single_running="true"
    fi

    for vm in "${ha_vms[@]}"; do
      if vm_is_running "${vm}"; then
        ha_running="true"
        break
      fi
    done

    if [[ "${single_running}" == "true" && "${ha_running}" == "true" ]]; then
      log_error "Os dois cenários ('single' e 'ha') estão em execução simultaneamente."
      log_info "Informe explicitamente o cenário desejado com: --mode single ou --mode ha"
      exit 1
    elif [[ "${single_running}" == "true" ]]; then
      MODE="single"
      log_info "Cenário detectado automaticamente via VirtualBox: single"
    elif [[ "${ha_running}" == "true" ]]; then
      MODE="ha"
      log_info "Cenário detectado automaticamente via VirtualBox: ha"
    else
      log_error "Nenhuma VM dos cenários 'single' ou 'ha' está em execução."
      log_info "Inicialize primeiro o cluster usando na raiz do projeto:"
      log_info "  ./start.sh              # para Single-Node"
      log_info "  ./start.sh --mode ha    # para High Availability"
      exit 1
    fi
  fi

  init_topology

  if [[ ! -s "${KUBECONFIG_PATH}" || ! -s "${TALOSCONFIG_PATH}" ]]; then
    log_error "Configurações não encontradas para o cenário '${MODE}' em ${CLUSTER_DIR}."
    log_info "Execute primeiro na raiz do projeto: ./start.sh --mode ${MODE}"
    exit 1
  fi

  export TALOSCONFIG="${TALOSCONFIG_PATH}"
  export KUBECONFIG="${KUBECONFIG_PATH}"

  if ! check_scenario_vms; then
    log_warn "Nem todas as VMs do cenário '${MODE}' existem no VirtualBox. Ausentes: ${MISSING_VMS[*]}"
  fi
}

# Verifica se a API do Kubernetes está acessível e se há ao menos 1 nó Ready
ensure_cluster_accessible() {
  log_step "Validando acesso ao cluster Kubernetes (cenário: ${MODE})"

  if ! kubectl --request-timeout=8s get nodes -o wide >/dev/null 2>&1; then
    log_error "Não foi possível comunicar com a API do Kubernetes (${KUBECONFIG_PATH})."
    log_info "Verifique se o cluster '${MODE}' foi iniciado com: ./start.sh --mode ${MODE}"
    exit 1
  fi

  local ready_nodes total_nodes
  total_nodes=$(kubectl get nodes --no-headers 2>/dev/null | wc -l | tr -d ' ')
  ready_nodes=$(kubectl get nodes --no-headers 2>/dev/null | awk '$2 == "Ready" {c++} END {print c+0}')

  if (( ready_nodes == 0 )); then
    log_error "Nenhum nó está em estado Ready no cenário '${MODE}'."
    kubectl get nodes -o wide || true
    exit 1
  fi

  log_ok "Cluster '${CLUSTER_NAME}' acessível (${ready_nodes}/${total_nodes} nós Ready)."
}

# Dado o nome de uma VM do cenário, retorna o IP configurado em common.sh
get_ip_for_vm() {
  local target_vm="$1"
  local i
  for i in "${!CP_NAMES[@]}"; do
    if [[ "${CP_NAMES[$i]}" == "${target_vm}" ]]; then
      echo "${CP_IPS[$i]}"
      return 0
    fi
  done
  for i in "${!WORKER_NAMES[@]}"; do
    if [[ "${WORKER_NAMES[$i]}" == "${target_vm}" ]]; then
      echo "${WORKER_IPS[$i]}"
      return 0
    fi
  done
  return 1
}

# Dado um IP da rede Host-only, retorna o nome da VM correspondente
get_vm_for_ip() {
  local target_ip="$1"
  local i
  for i in "${!CP_IPS[@]}"; do
    if [[ "${CP_IPS[$i]}" == "${target_ip}" ]]; then
      echo "${CP_NAMES[$i]}"
      return 0
    fi
  done
  for i in "${!WORKER_IPS[@]}"; do
    if [[ "${WORKER_IPS[$i]}" == "${target_ip}" ]]; then
      echo "${WORKER_NAMES[$i]}"
      return 0
    fi
  done
  return 1
}

# Dado um IP (InternalIP), retorna o nome do Node no Kubernetes
get_k8s_node_by_ip() {
  local target_ip="$1"
  kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.addresses[?(@.type=="InternalIP")].address}{"\n"}{end}' 2>/dev/null \
    | awk -v ip="${target_ip}" '$2 == ip {print $1; exit}'
}

# Dado o nome de um Node no Kubernetes, retorna seu InternalIP
get_ip_by_k8s_node() {
  local node_name="$1"
  kubectl get node "${node_name}" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}' 2>/dev/null || true
}

# Retorna verdadeiro se a VM for um Control Plane
is_control_plane_vm() {
  local vm_name="$1"
  local cp
  for cp in "${CP_NAMES[@]}"; do
    if [[ "${cp}" == "${vm_name}" ]]; then
      return 0
    fi
  done
  return 1
}
