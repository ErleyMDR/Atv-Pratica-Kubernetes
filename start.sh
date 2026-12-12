#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# start.sh — Inicialização dos cenários (VMs e Cluster Kubernetes com Talos)
#
# Responsabilidade:
#   1. Validar se todas as VMs do cenário selecionado (single ou ha) já existem
#      no VirtualBox e se os arquivos de configuração do cluster já existem.
#   2. Caso falte alguma VM ou configuração, executar automaticamente setup.sh
#      para criar/provisionar o cenário.
#   3. Caso VMs e configurações já existam, apenas iniciar a rede, ligar as VMs,
#      aguardar a disponibilidade da API do Talos/Kubernetes e validar o cluster.
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

CHECK_ONLY="false"
STOP_MODE="false"
SKIP_HEALTH="false"

usage() {
  cat <<EOF
Uso: $(basename "$0") [opções]

Inicializa um cenário Kubernetes com Talos Linux (single ou ha).
Valida se as VMs e configurações já existem; se algo estiver ausente,
executa automaticamente setup.sh para criar o cenário.

Opções:
  -m, --mode <single|ha>    Cenário a inicializar (padrão: single)
                              single: 1 VM (talos-controlplane)
                              ha:     3 Control Planes + 3 Workers
      --cluster-name <nome> Nome do cluster (padrão: talos-cluster / talos-cluster-ha)
      --cluster-dir <dir>   Diretório de configs (padrão: ~/talos-cluster / ~/talos-cluster-ha)
      --endpoint <ip>       IP do endpoint da API Kubernetes (padrão: 192.168.56.101 em single, 192.168.56.201 em ha)
      --gui                 Inicia as VMs com interface gráfica
      --headless            Inicia as VMs em modo headless (padrão)
      --skip-health         Pula talosctl health na inicialização (mais rápido)
      --check               Apenas valida existência de VMs e configs (não inicia nem cria)
      --stop                Desliga as VMs do cenário selecionado
      --iso <caminho>       (Repassado ao setup.sh se precisar criar) Caminho da ISO Talos
      --talos-version <ver> (Repassado ao setup.sh se precisar criar) Versão do Talos
      --remove-taint        Remove taint do Control Plane
      --keep-taint          Mantém o taint do Control Plane
      --force               Força execução do setup.sh com --force
  -h, --help                Exibe esta ajuda

Exemplos:
  ./$(basename "$0")                  # Valida e inicia cenário Single-Node (chama setup.sh se faltar algo)
  ./$(basename "$0") --mode ha        # Valida e inicia cenário HA (3 CP + 3 Worker)
  ./$(basename "$0") --check          # Apenas verifica se Single-Node já está criado
  ./$(basename "$0") --mode ha --stop # Desliga todas as VMs do cenário HA
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -m|--mode)
        MODE="${2:?Faltou valor para --mode (single|ha)}"
        shift 2
        ;;
      --cluster-name)
        CLUSTER_NAME="${2:?Faltou nome para --cluster-name}"
        shift 2
        ;;
      --cluster-dir)
        CLUSTER_DIR="${2:?Faltou diretório para --cluster-dir}"
        shift 2
        ;;
      --endpoint)
        CUSTOM_ENDPOINT_IP="${2:?Faltou IP para --endpoint}"
        shift 2
        ;;
      --iso)
        ISO_PATH="${2:?Faltou caminho para --iso}"
        ISO_EXPLICIT="true"
        shift 2
        ;;
      --talos-version)
        TALOS_VERSION="${2:?Faltou versão para --talos-version}"
        shift 2
        ;;
      --gui)
        VM_START_TYPE="gui"
        shift
        ;;
      --headless)
        VM_START_TYPE="headless"
        shift
        ;;
      --remove-taint)
        REMOVE_TAINT="true"
        REMOVE_TAINT_EXPLICIT="true"
        shift
        ;;
      --keep-taint)
        REMOVE_TAINT="false"
        REMOVE_TAINT_EXPLICIT="true"
        shift
        ;;
      --skip-health)
        SKIP_HEALTH="true"
        shift
        ;;
      --check)
        CHECK_ONLY="true"
        shift
        ;;
      --stop)
        STOP_MODE="true"
        shift
        ;;
      --force)
        FORCE_REGEN="true"
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        log_error "Opção desconhecida: $1"
        usage
        exit 1
        ;;
    esac
  done
}

# ------------------------------------------------------------------------------
# Validação da existência de VMs e configurações do cenário
# ------------------------------------------------------------------------------
validate_scenario_presence() {
  log_step "Validando existência das VMs e configurações do cenário '${MODE}'"

  local vms_ok="false"
  local configs_ok="false"

  if check_scenario_vms; then
    vms_ok="true"
    log_ok "VMs existentes (${#EXISTING_VMS[@]}/${#ALL_VMS[@]}): ${EXISTING_VMS[*]}"
  else
    if [[ ${#EXISTING_VMS[@]} -gt 0 ]]; then
      log_info "VMs já existentes: ${EXISTING_VMS[*]}"
    fi
    log_warn "VMs ausentes (${#MISSING_VMS[@]}/${#ALL_VMS[@]}): ${MISSING_VMS[*]}"
  fi

  if check_scenario_configs; then
    configs_ok="true"
    log_ok "Configurações existentes em ${CLUSTER_DIR} (${#EXISTING_CONFIGS[@]}/${#REQUIRED_CONFIG_FILES[@]})."
  else
    if [[ ${#EXISTING_CONFIGS[@]} -gt 0 ]]; then
      log_info "Configurações encontradas: ${EXISTING_CONFIGS[*]}"
    fi
    log_warn "Configurações ausentes (${#MISSING_CONFIGS[@]}/${#REQUIRED_CONFIG_FILES[@]}): ${MISSING_CONFIGS[*]}"
  fi

  if [[ "${vms_ok}" == "true" && "${configs_ok}" == "true" ]]; then
    return 0
  fi
  return 1
}

run_setup_script() {
  local setup_script="${SCRIPT_DIR}/setup.sh"
  if [[ ! -f "${setup_script}" ]]; then
    log_error "Script setup.sh não encontrado em: ${setup_script}"
    exit 1
  fi

  # Alerta útil se VMs já existem mas faltam arquivos PKI/config base
  if [[ ${#EXISTING_VMS[@]} -gt 0 && ( ! -s "${TALOSCONFIG_PATH}" || ! -s "${CLUSTER_DIR}/controlplane.yaml" ) ]]; then
    log_warn "Algumas VMs já existem, mas talosconfig ou controlplane.yaml está ausente."
    log_warn "Se essas VMs já tinham Talos instalado com outra PKI, recrie-as com:"
    log_warn "  ./setup.sh --mode ${MODE} --destroy && ./setup.sh --mode ${MODE} --force"
  fi

  local setup_args=(
    --mode "${MODE}"
    --cluster-name "${CLUSTER_NAME}"
    --cluster-dir "${CLUSTER_DIR}"
    "--${VM_START_TYPE}"
  )

  if [[ -n "${ISO_EXPLICIT}" ]]; then
    setup_args+=(--iso "${ISO_PATH}")
  fi
  if [[ -n "${TALOS_VERSION}" ]]; then
    setup_args+=(--talos-version "${TALOS_VERSION}")
  fi
  if [[ -n "${CUSTOM_ENDPOINT_IP}" ]]; then
    setup_args+=(--endpoint "${CUSTOM_ENDPOINT_IP}")
  fi
  if [[ -n "${REMOVE_TAINT_EXPLICIT}" ]]; then
    if [[ "${REMOVE_TAINT}" == "true" ]]; then
      setup_args+=(--remove-taint)
    else
      setup_args+=(--keep-taint)
    fi
  fi
  if [[ "${FORCE_REGEN}" == "true" ]]; then
    setup_args+=(--force)
  fi

  log_step "Executando setup.sh para criar/completar o cenário '${MODE}'"
  log_info "Comando: bash ${setup_script} ${setup_args[*]}"
  exec bash "${setup_script}" "${setup_args[@]}"
}

# ------------------------------------------------------------------------------
# Inicialização de um cenário já existente (sem executar setup.sh)
# ------------------------------------------------------------------------------
boot_existing_scenario() {
  log_ok "Cenário '${MODE}' já existe (VMs e configurações validadas). Pulando setup.sh."

  check_conflicting_running_vms
  setup_hostonly_network

  log_step "Verificando mídia óptica das VMs (garantir boot pelo disco)"
  eject_scenario_isos true

  start_scenario_vms

  # Caso alguma VM estivesse em estado 'saved', ejeta eventual ISO pendente após retomar
  eject_scenario_isos false

  export TALOSCONFIG="${TALOSCONFIG_PATH}"
  export KUBECONFIG="${KUBECONFIG_PATH}"

  log_step "Aguardando serviços do Talos e do Kubernetes iniciarem"
  local ip
  for ip in "${CP_IPS[@]}" "${WORKER_IPS[@]}"; do
    wait_for_talos_authenticated "${ip}" "${WAIT_TIMEOUT_BOOT}" 0
  done

  wait_for_port "${CLUSTER_ENDPOINT_IP}" 6443 "Kubernetes API Server" "${WAIT_TIMEOUT_BOOT}"

  ensure_kubeconfig_endpoint

  if [[ "${SKIP_HEALTH}" != "true" ]]; then
    verify_cluster_health
  else
    log_info "Pulando talosctl health (--skip-health)."
  fi

  validate_cluster
  configure_control_plane_taint
  print_summary "Cenário inicializado com sucesso!"
}

# ------------------------------------------------------------------------------
# Fluxo principal
# ------------------------------------------------------------------------------
main() {
  parse_args "$@"
  init_topology

  if [[ "${STOP_MODE}" == "true" ]]; then
    stop_scenario_vms
    exit 0
  fi

  check_prerequisites

  if [[ "${CHECK_ONLY}" == "true" ]]; then
    if validate_scenario_presence; then
      log_ok "Cenário '${MODE}' pronto para inicialização direta (setup.sh NÃO é necessário)."
      exit 0
    else
      log_warn "Cenário '${MODE}' incompleto (setup.sh SERÁ executado ao rodar start.sh)."
      exit 1
    fi
  fi

  if [[ "${FORCE_REGEN}" == "true" ]]; then
    log_warn "Flag --force informada. Delegando para setup.sh..."
    run_setup_script
  fi

  if validate_scenario_presence; then
    boot_existing_scenario
  else
    log_warn "VMs e/ou configurações ausentes para o cenário '${MODE}'. Acionando setup.sh..."
    run_setup_script
  fi
}

main "$@"
