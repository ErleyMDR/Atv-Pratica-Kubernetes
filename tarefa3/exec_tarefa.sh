#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# tarefa3/exec_tarefa.sh — Tarefa 3: Menu interativo de Load Balancing e Ingress
#
# Demonstra o roteamento HTTP via Traefik Ingress (/api e /web) e o balanceamento
# de carga entre Pods/Nodes/VMs escolhendo o sufixo de IP do nó de destino.
# Encerra quando o usuário escolhe sair (0/q) ou pressiona Ctrl+C.
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=../common.sh
source "${REPO_ROOT}/common.sh"

NAMESPACE="${NAMESPACE:-default}"
TRAEFIK_NAMESPACE="${TRAEFIK_NAMESPACE:-traefik}"
NO_SETUP="false"
HTTP_NODEPORT="30080"
IP_PREFIX="192.168.56"

# Populados dinamicamente conforme o cenário (single ou ha)
AVAILABLE_SUFFIXES=()
AVAILABLE_VMS=()
DEFAULT_SUFFIX=""

usage() {
  cat <<EOF
Uso: $(basename "$0") [opções]

Abre um menu interativo em loop para disparar requisições HTTP em /api e /web
escolhendo o sufixo de IP do nó (192.168.56.<sufixo>), demonstrando o
load balancing e os nós/VMs onde os Pods respondem.

Opções:
  -m, --mode <single|ha>  Cenário alvo (se omitido, detecta automaticamente)
  -n, --namespace <ns>    Namespace das aplicações/Ingress (padrão: default)
      --no-setup          Não chama setup_tarefa.sh automaticamente caso falte algum recurso
  -h, --help              Exibe esta ajuda

Exemplos:
  ./$(basename "$0")
  ./$(basename "$0") -m ha
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -m|--mode)
        MODE="${2:?Faltou valor para --mode (single|ha)}"
        MODE_EXPLICIT="true"
        shift 2
        ;;
      -n|--namespace)
        NAMESPACE="${2:?Faltou valor para --namespace}"
        shift 2
        ;;
      --no-setup)
        NO_SETUP="true"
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

handle_interrupt() {
  echo ""
  log_info "Encerrando demonstração da Tarefa 3 (Ctrl+C)."
  exit 0
}

trap handle_interrupt INT TERM

validate_or_setup_tarefa3() {
  log_step "Validando recursos da Tarefa 3 (Traefik, app-web, app-api e apps-ingress)"

  local missing=()
  local traefik_ready web_ready api_ready

  traefik_ready=$(kubectl get deployment traefik -n "${TRAEFIK_NAMESPACE}" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)
  [[ "${traefik_ready:-0}" -ge 1 ]] || missing+=("traefik")

  web_ready=$(kubectl get deployment app-web -n "${NAMESPACE}" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)
  [[ "${web_ready:-0}" -ge 1 ]] || missing+=("deployment/app-web")

  api_ready=$(kubectl get deployment app-api -n "${NAMESPACE}" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)
  [[ "${api_ready:-0}" -ge 1 ]] || missing+=("deployment/app-api")

  kubectl get ingress apps-ingress -n "${NAMESPACE}" >/dev/null 2>&1 || missing+=("ingress/apps-ingress")

  if [[ ${#missing[@]} -gt 0 ]]; then
    if [[ "${NO_SETUP}" == "true" ]]; then
      log_error "Recursos ausentes ou não prontos: ${missing[*]}"
      log_info "Execute primeiro: ${SCRIPT_DIR}/setup_tarefa.sh --mode ${MODE} --namespace ${NAMESPACE}"
      exit 1
    fi
    log_warn "Recursos ausentes/pendentes (${missing[*]}). Acionando setup_tarefa.sh..."
    bash "${SCRIPT_DIR}/setup_tarefa.sh" --mode "${MODE}" --namespace "${NAMESPACE}"
  else
    log_ok "Traefik, app-web, app-api e apps-ingress estão prontos."
  fi

  local detected_port
  detected_port=$(kubectl get svc traefik -n "${TRAEFIK_NAMESPACE}" -o jsonpath='{.spec.ports[?(@.name=="web")].nodePort}' 2>/dev/null || true)
  HTTP_NODEPORT="${detected_port:-30080}"
}

build_node_suffix_options() {
  AVAILABLE_SUFFIXES=()
  AVAILABLE_VMS=()

  IP_PREFIX="${BOOTSTRAP_IP%.*}"

  local i suffix
  for i in "${!CP_IPS[@]}"; do
    suffix="${CP_IPS[$i]##*.}"
    AVAILABLE_SUFFIXES+=("${suffix}")
    AVAILABLE_VMS+=("${CP_NAMES[$i]}")
  done

  for i in "${!WORKER_IPS[@]}"; do
    suffix="${WORKER_IPS[$i]##*.}"
    AVAILABLE_SUFFIXES+=("${suffix}")
    AVAILABLE_VMS+=("${WORKER_NAMES[$i]}")
  done

  DEFAULT_SUFFIX="${AVAILABLE_SUFFIXES[0]}"
}

is_valid_suffix() {
  local candidate="$1"
  local s
  for s in "${AVAILABLE_SUFFIXES[@]}"; do
    if [[ "${s}" == "${candidate}" ]]; then
      return 0
    fi
  done
  return 1
}

get_vm_by_suffix() {
  local candidate="$1"
  local i
  for i in "${!AVAILABLE_SUFFIXES[@]}"; do
    if [[ "${AVAILABLE_SUFFIXES[$i]}" == "${candidate}" ]]; then
      echo "${AVAILABLE_VMS[$i]}"
      return 0
    fi
  done
  echo "desconhecida"
}

show_pods_distribution() {
  echo ""
  log_info "Distribuição atual dos Pods (app-web e app-api):"
  kubectl get pods -n "${NAMESPACE}" -l 'app in (app-web,app-api)' -o wide
}

print_menu() {
  echo ""
  echo "======================================================================"
  echo " Tarefa 3 — Demonstração de Ingress & Load Balancing (Cenário: ${MODE})"
  echo " Base: http://${IP_PREFIX}.<sufixo>:${HTTP_NODEPORT}  (/api | /web)"
  echo "======================================================================"
  echo " Sufixos de IP disponíveis:"
  local i
  for i in "${!AVAILABLE_SUFFIXES[@]}"; do
    printf "   - %-3s -> %s.%s (%s)\n" "${AVAILABLE_SUFFIXES[$i]}" "${IP_PREFIX}" "${AVAILABLE_SUFFIXES[$i]}" "${AVAILABLE_VMS[$i]}"
  done
  echo "----------------------------------------------------------------------"
  echo " [1] Requisição única em /api (JSON)"
  echo " [2] Requisição única em /web (HTML)"
  echo " [3] Rajada de requisições em /api (demonstrar load balancing)"
  echo " [4] Rajada de requisições em /web (demonstrar load balancing)"
  echo " [5] Testar todos os nós em sequência (/api e /web)"
  echo " [6] Mostrar distribuição atual dos Pods nos Nodes"
  echo " [0] Sair (ou Ctrl+C)"
  echo "======================================================================"
}

prompt_suffix() {
  local input_suffix
  printf "Informe o sufixo do IP [%s]: " "${DEFAULT_SUFFIX}" >&2
  if ! IFS= read -r input_suffix; then
    return 1
  fi
  input_suffix="${input_suffix:-${DEFAULT_SUFFIX}}"

  if ! is_valid_suffix "${input_suffix}"; then
    log_warn "Sufixo '${input_suffix}' inválido para o cenário '${MODE}'. Opções: ${AVAILABLE_SUFFIXES[*]}"
    return 2
  fi
  echo "${input_suffix}"
}

prompt_burst_count() {
  local count
  printf "Quantidade de requisições [4]: " >&2
  if ! IFS= read -r count; then
    return 1
  fi
  count="${count:-4}"
  if ! [[ "${count}" =~ ^[0-9]+$ ]] || (( count < 1 || count > 50 )); then
    log_warn "Quantidade inválida '${count}' (use inteiro entre 1 e 50)."
    return 2
  fi
  echo "${count}"
}

do_request() {
  local suffix="$1"
  local path="$2"
  local idx_label="${3:-}"
  local url="http://${IP_PREFIX}.${suffix}:${HTTP_NODEPORT}${path}"
  local vm_name
  vm_name=$(get_vm_by_suffix "${suffix}")

  echo ""
  echo -e "${BLUE}>>>${NC} ${idx_label}GET ${url}  [entrada via VM: ${vm_name}]"
  if ! curl -sS --max-time 5 "${url}"; then
    log_error "Falha ao conectar em ${url}"
  fi
}

interactive_loop() {
  show_pods_distribution

  local choice suffix count rc i
  while true; do
    print_menu
    printf "Escolha uma opção: "
    if ! IFS= read -r choice; then
      echo ""
      log_info "Entrada encerrada (EOF). Saindo..."
      break
    fi

    case "${choice}" in
      1)
        rc=0
        suffix=$(prompt_suffix) || rc=$?
        if (( rc == 1 )); then break; fi
        if (( rc == 0 )); then do_request "${suffix}" "/api"; fi
        ;;
      2)
        rc=0
        suffix=$(prompt_suffix) || rc=$?
        if (( rc == 1 )); then break; fi
        if (( rc == 0 )); then do_request "${suffix}" "/web"; fi
        ;;
      3)
        rc=0
        suffix=$(prompt_suffix) || rc=$?
        if (( rc == 1 )); then break; fi
        if (( rc != 0 )); then continue; fi
        count=$(prompt_burst_count) || rc=$?
        if (( rc == 1 )); then break; fi
        if (( rc == 0 )); then
          for (( i = 1; i <= count; i++ )); do
            do_request "${suffix}" "/api" "[${i}/${count}] "
          done
        fi
        ;;
      4)
        rc=0
        suffix=$(prompt_suffix) || rc=$?
        if (( rc == 1 )); then break; fi
        if (( rc != 0 )); then continue; fi
        count=$(prompt_burst_count) || rc=$?
        if (( rc == 1 )); then break; fi
        if (( rc == 0 )); then
          for (( i = 1; i <= count; i++ )); do
            do_request "${suffix}" "/web" "[${i}/${count}] "
          done
        fi
        ;;
      5)
        for suffix in "${AVAILABLE_SUFFIXES[@]}"; do
          do_request "${suffix}" "/api" "[ALL] "
          do_request "${suffix}" "/web" "[ALL] "
        done
        ;;
      6)
        show_pods_distribution
        ;;
      0|q|Q|sair|exit)
        log_info "Saindo da demonstração da Tarefa 3."
        break
        ;;
      *)
        log_warn "Opção inválida: '${choice}'. Escolha entre 0 e 6."
        ;;
    esac
  done
}

main() {
  parse_args "$@"
  check_prerequisites curl
  detect_or_validate_scenario
  ensure_cluster_accessible
  validate_or_setup_tarefa3
  build_node_suffix_options
  interactive_loop
}

main "$@"
