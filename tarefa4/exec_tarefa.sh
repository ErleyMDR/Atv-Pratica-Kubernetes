#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# tarefa4/exec_tarefa.sh — Tarefa 4: Upgrade Kubernetes + Rolling Upgrade Talos +
#                    Rollback por nó + Validação de 0 Downtime (curl em loop)
#
# Responsabilidades:
#   1. Iniciar processo separado em background (curl em loop) para validar 0 downtime
#   2. Executar upgrade do Kubernetes (talosctl upgrade-k8s) e verificar saída
#   3. Executar drain + talosctl upgrade nó a nó (ordem segura), validando reboot
#      imutável e uncordon; pausa após cada nó (obrigatório após o 1º) para
#      o usuário escolher entre continuar, fazer rollback ou parar
#   4. Gerar relatório Markdown resumo_tarefa4.md com métricas de 0 downtime
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=../common.sh
source "${REPO_ROOT}/common.sh"

TARGET_K8S_VERSION="${TARGET_K8S_VERSION:-1.37.2}"
TARGET_TALOS_VERSION="${TARGET_TALOS_VERSION:-v1.15.0-rc.0}"
CUSTOM_IMAGE=""
TARGET_IMAGE=""
REBOOT_MODE="default"
SKIP_K8S="false"
FORCE_K8S="false"
FORCE_TALOS="false"
RESET_NAT="false"
ROLLBACK_TARGET=""

MONITOR_ENABLED="true"
MONITOR_URL=""
MONITOR_INTERVAL="${MONITOR_INTERVAL:-2}"
MONITOR_PID=""
MONITOR_STOP_FILE=""
MONITOR_LOG=""
MONITOR_SUMMARY=""

OUT_DIR=""
CURRENT_DRAINED_NODE=""

# Registro por nó para o relatório
NODE_REPORT_ROWS=""
K8S_UPGRADE_STATUS="Pulado (já na versão alvo)"

# Estatísticas do monitor
MON_TOTAL=0
MON_OK=0
MON_FAIL=0
MON_AVAIL="N/A"
ZERO_DOWNTIME="N/A"

usage() {
  cat <<EOF
Uso: $(basename "$0") [opções]

Executa o upgrade do Kubernetes (se necessário), conduz o rolling upgrade do
Talos Linux nó a nó (pausando após o 1º nó para confirmação), oferece rollback
por nó e valida 0 downtime através de curl em loop em processo paralelo.

Opções:
  -m, --mode <single|ha>        Cenário alvo (se omitido, detecta automaticamente)
      --k8s-version <ver>       Versão alvo do Kubernetes (padrão: 1.37.2)
      --talos-version <ver>     Versão alvo do Talos Linux (padrão: v1.15.0-rc.0)
      --image <ref>             Imagem completa do instalador Talos
                                (padrão: schematic de controlplane.yaml + --talos-version)
      --skip-k8s                Pula etapa de upgrade do Kubernetes
      --force-k8s               Executa talosctl upgrade-k8s mesmo se já na versão alvo
      --force-talos             Executa talosctl upgrade mesmo se o nó já estiver na versão alvo
      --reboot-mode <modo>      Modo de reboot do Talos: default | powercycle (padrão: default)
      --reset-nat               Reseta link NAT da VM (setlinkstate1 off/on) antes do upgrade
      --monitor-url <url>       URL do loop curl (padrão: auto-detecta /api do Traefik)
      --monitor-interval <seg>  Intervalo em segundos do loop curl (padrão: 2)
      --no-monitor              Desativa o processo em background de monitoramento HTTP
      --rollback <vm|ip>        Executa rollback controlado (drain -> rollback -> uncordon) no nó
      --out-dir <dir>           Diretório de saída dos logs e relatório
  -h, --help                    Exibe esta ajuda

Exemplos:
  ./$(basename "$0")
  ./$(basename "$0") --reset-nat
  ./$(basename "$0") --rollback talos-worker-2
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
      --k8s-version)
        TARGET_K8S_VERSION="${2:?Faltou versão para --k8s-version}"
        shift 2
        ;;
      --talos-version)
        TARGET_TALOS_VERSION="${2:?Faltou versão para --talos-version}"
        shift 2
        ;;
      --image)
        CUSTOM_IMAGE="${2:?Faltou imagem para --image}"
        shift 2
        ;;
      --skip-k8s)
        SKIP_K8S="true"
        shift
        ;;
      --force-k8s)
        FORCE_K8S="true"
        shift
        ;;
      --force-talos)
        FORCE_TALOS="true"
        shift
        ;;
      --reboot-mode)
        REBOOT_MODE="${2:?Faltou valor para --reboot-mode}"
        shift 2
        ;;
      --reset-nat)
        RESET_NAT="true"
        shift
        ;;
      --monitor-url)
        MONITOR_URL="${2:?Faltou URL para --monitor-url}"
        shift 2
        ;;
      --monitor-interval)
        MONITOR_INTERVAL="${2:?Faltou valor para --monitor-interval}"
        shift 2
        ;;
      --no-monitor)
        MONITOR_ENABLED="false"
        shift
        ;;
      --rollback)
        ROLLBACK_TARGET="${2:?Faltou VM ou IP para --rollback}"
        shift 2
        ;;
      --out-dir)
        OUT_DIR="${2:?Faltou diretório para --out-dir}"
        shift 2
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

  TARGET_K8S_VERSION="${TARGET_K8S_VERSION#v}"
  if [[ "${TARGET_TALOS_VERSION}" != v* ]]; then
    TARGET_TALOS_VERSION="v${TARGET_TALOS_VERSION}"
  fi
}

cleanup_on_exit() {
  local exit_code=$?

  if [[ -n "${CURRENT_DRAINED_NODE}" ]]; then
    log_warn "Encerrando com nó '${CURRENT_DRAINED_NODE}' ainda em drain. Executando uncordon..."
    kubectl uncordon "${CURRENT_DRAINED_NODE}" >/dev/null 2>&1 || true
    CURRENT_DRAINED_NODE=""
  fi

  stop_downtime_monitor || true
  exit "${exit_code}"
}

trap cleanup_on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ------------------------------------------------------------------------------
# Processo separado em background: curl em loop para validar 0 downtime
# ------------------------------------------------------------------------------
resolve_monitor_url() {
  if [[ -n "${MONITOR_URL}" ]]; then
    return 0
  fi

  local traefik_port
  traefik_port=$(kubectl get svc traefik -n traefik -o jsonpath='{.spec.ports[?(@.name=="web")].nodePort}' 2>/dev/null || true)
  if [[ -z "${traefik_port}" ]]; then
    return 1
  fi

  local probe_ip="${BOOTSTRAP_IP}"
  # Em HA, prefere um IP de nó que não seja o último nem o primeiro a ser reiniciado se possível;
  # por padrão usa BOOTSTRAP_IP (192.168.56.201) que fica ativo durante todos os Workers e CPs secundários.
  MONITOR_URL="http://${probe_ip}:${traefik_port}/api"
  return 0
}

downtime_monitor_worker() {
  local url="$1"
  local interval="$2"
  local logfile="$3"
  local stopfile="$4"
  local tmp_body="/tmp/t4_mon_body_$$.tmp"

  while [[ ! -f "${stopfile}" ]]; do
    local ts result code time_s body
    ts=$(date -Is)
    result=$(curl -sS --max-time 3 -o "${tmp_body}" -w "%{http_code} %{time_total}" "${url}" 2>/dev/null || echo "000 3.000")
    code="${result%% *}"
    time_s="${result#* }"
    body=$(tr -d '\r\n' < "${tmp_body}" 2>/dev/null | cut -c1-120 || true)
    echo "${ts} | HTTP ${code} | ${time_s}s | ${body}" >> "${logfile}"
    sleep "${interval}"
  done

  rm -f "${tmp_body}"
}

start_downtime_monitor() {
  if [[ "${MONITOR_ENABLED}" != "true" ]]; then
    log_info "Monitoramento HTTP de 0 downtime desativado (--no-monitor)."
    return 0
  fi

  if ! resolve_monitor_url; then
    log_warn "Traefik/aplicação da Tarefa 3 não detectados para monitor automático."
    log_info "Para validar 0 downtime via curl, rode './tarefa3/setup_tarefa.sh' antes ou informe --monitor-url."
    MONITOR_ENABLED="false"
    return 0
  fi

  local test_code
  test_code=$(curl -sS --max-time 4 -o /dev/null -w "%{http_code}" "${MONITOR_URL}" 2>/dev/null || echo "000")
  if [[ "${test_code}" != "200" ]]; then
    log_warn "Endpoint de monitor '${MONITOR_URL}' respondeu HTTP ${test_code} (esperado 200). Monitor desativado."
    MONITOR_ENABLED="false"
    return 0
  fi

  MONITOR_LOG="${OUT_DIR}/downtime_monitor.log"
  MONITOR_SUMMARY="${OUT_DIR}/downtime_summary.env"
  MONITOR_STOP_FILE="${OUT_DIR}/.monitor_stop"
  rm -f "${MONITOR_STOP_FILE}"
  : > "${MONITOR_LOG}"

  downtime_monitor_worker "${MONITOR_URL}" "${MONITOR_INTERVAL}" "${MONITOR_LOG}" "${MONITOR_STOP_FILE}" &
  MONITOR_PID=$!
  log_ok "Monitor de 0 downtime iniciado em processo separado (PID=${MONITOR_PID}, URL=${MONITOR_URL}, intervalo=${MONITOR_INTERVAL}s)."
}

compute_monitor_stats() {
  if [[ -z "${MONITOR_LOG}" || ! -f "${MONITOR_LOG}" ]]; then
    return 0
  fi

  MON_TOTAL=$(wc -l < "${MONITOR_LOG}" | tr -d ' ')
  MON_OK=$(grep -c "| HTTP 200 |" "${MONITOR_LOG}" || true)
  MON_FAIL=$((MON_TOTAL - MON_OK))

  if (( MON_TOTAL > 0 )); then
    MON_AVAIL=$(awk -v ok="${MON_OK}" -v tot="${MON_TOTAL}" 'BEGIN {printf "%.2f%%", (ok * 100.0) / tot}')
    if (( MON_FAIL == 0 )); then
      ZERO_DOWNTIME="SIM (0 falhas em ${MON_TOTAL} requisições)"
    else
      ZERO_DOWNTIME="NAO (${MON_FAIL} falha(s) em ${MON_TOTAL} requisições)"
    fi
  fi
}

stop_downtime_monitor() {
  if [[ -n "${MONITOR_PID}" ]]; then
    if [[ -n "${MONITOR_STOP_FILE}" ]]; then
      touch "${MONITOR_STOP_FILE}"
    fi
    if kill -0 "${MONITOR_PID}" >/dev/null 2>&1; then
      wait "${MONITOR_PID}" 2>/dev/null || true
    fi
    MONITOR_PID=""
    compute_monitor_stats
    if [[ -n "${MONITOR_SUMMARY}" ]]; then
      cat > "${MONITOR_SUMMARY}" <<EOF
MONITOR_URL=${MONITOR_URL}
MON_TOTAL=${MON_TOTAL}
MON_OK=${MON_OK}
MON_FAIL=${MON_FAIL}
MON_AVAIL=${MON_AVAIL}
ZERO_DOWNTIME="${ZERO_DOWNTIME}"
EOF
    fi
  fi
}

# ------------------------------------------------------------------------------
# Upgrade do Kubernetes (talosctl upgrade-k8s)
# ------------------------------------------------------------------------------
run_kubernetes_upgrade() {
  if [[ "${SKIP_K8S}" == "true" ]]; then
    log_step "Pulando etapa de upgrade do Kubernetes (--skip-k8s)"
    K8S_UPGRADE_STATUS="Pulado (--skip-k8s)"
    return 0
  fi

  log_step "Verificando versão do Kubernetes para upgrade (alvo: v${TARGET_K8S_VERSION})"
  local needs_k8s="false"
  local node ver
  while read -r node ver; do
    [[ -z "${node}" ]] && continue
    if [[ "${ver}" != "v${TARGET_K8S_VERSION}" ]]; then
      needs_k8s="true"
      log_info "Nó '${node}' está em ${ver} (abaixo/diferente de v${TARGET_K8S_VERSION})."
    fi
  done < <(kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.nodeInfo.kubeletVersion}{"\n"}{end}')

  if [[ "${needs_k8s}" != "true" && "${FORCE_K8S}" != "true" ]]; then
    log_ok "Todos os nós já estão no Kubernetes v${TARGET_K8S_VERSION}. Pulando upgrade-k8s (use --force-k8s para forçar)."
    K8S_UPGRADE_STATUS="Já atualizado (v${TARGET_K8S_VERSION})"
    return 0
  fi

  log_step "Executando upgrade do Kubernetes para v${TARGET_K8S_VERSION} (talosctl upgrade-k8s)"
  local k8s_log="${OUT_DIR}/k8s_upgrade.log"

  if talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${BOOTSTRAP_IP}" --nodes "${BOOTSTRAP_IP}" \
       upgrade-k8s --to "${TARGET_K8S_VERSION}" 2>&1 | tee "${k8s_log}"; then
    log_ok "Comando talosctl upgrade-k8s concluído."
  else
    log_error "talosctl upgrade-k8s falhou. Verifique ${k8s_log}."
    K8S_UPGRADE_STATUS="FALHOU (ver k8s_upgrade.log)"
    exit 1
  fi

  log_info "Verificando mensagens e versões após upgrade-k8s..."
  if grep -qiE "error|failed" "${k8s_log}"; then
    log_warn "Foram encontradas mensagens de erro/aviso em ${k8s_log}; confira abaixo:"
    grep -iE "error|failed" "${k8s_log}" || true
  else
    log_ok "Nenhuma mensagem de erro encontrada em ${k8s_log}."
  fi

  kubectl get nodes -o wide
  echo ""
  kubectl get pods -n kube-system -o wide
  K8S_UPGRADE_STATUS="Atualizado para v${TARGET_K8S_VERSION}"
}

# ------------------------------------------------------------------------------
# Helpers de drain, reset NAT, validação pós-reboot e rollback por nó
# ------------------------------------------------------------------------------
reset_vm_nat_link() {
  local vm="$1"
  log_info "Resetando link NAT (NIC 1) da VM '${vm}' no VirtualBox..."
  VBoxManage controlvm "${vm}" setlinkstate1 off >/dev/null 2>&1 || true
  sleep 2
  VBoxManage controlvm "${vm}" setlinkstate1 on >/dev/null 2>&1 || true
  sleep 2
}

drain_node_safe() {
  local k8s_node="$1"
  local vm="$2"
  local node_dir="$3"

  {
    echo "=== Pods antes do drain (${k8s_node} / ${vm}) — $(date -Is) ==="
    kubectl get pods -A -o wide
  } > "${node_dir}/pods_pre_drain.log"

  local pv_nodes
  pv_nodes=$(get_local_pv_nodes)
  if echo "${pv_nodes}" | grep -qx "${k8s_node}"; then
    log_warn "O nó '${k8s_node}' (${vm}) hospeda volume local (local-path). Pods presos a esse PV ficarão Pending durante a manutenção."
  fi

  if [[ "${MODE}" == "single" ]]; then
    log_warn "Cenário Single-Node: drain marcará o único nó como SchedulingDisabled."
  fi

  log_info "Executando kubectl drain '${k8s_node}'..."
  kubectl drain "${k8s_node}" \
    --ignore-daemonsets \
    --delete-emptydir-data \
    --force \
    --timeout=180s
  CURRENT_DRAINED_NODE="${k8s_node}"

  {
    echo "=== Nós e Pods após drain (${k8s_node}) — $(date -Is) ==="
    kubectl get nodes -o wide
    echo ""
    kubectl get pods -A -o wide
  } > "${node_dir}/pods_pos_drain.log"

  log_ok "Nó '${k8s_node}' drenado (SchedulingDisabled)."
}

uncordon_and_verify_node() {
  local k8s_node="$1"
  local ip="$2"
  local vm="$3"
  local node_dir="$4"

  log_info "Aguardando API autenticada do Talos após reboot em ${ip}:50000..."
  wait_for_talos_authenticated "${ip}" 360 8

  log_info "Verificando kubelet e serviços do Talos em ${ip}..."
  local waited=0
  while true; do
    local svc_out
    svc_out=$(talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${ip}" --nodes "${ip}" service kubelet 2>/dev/null || true)
    if echo "${svc_out}" | grep -q "STATE[[:space:]]*Running" && echo "${svc_out}" | grep -q "HEALTH[[:space:]]*OK"; then
      break
    fi
    if (( waited >= 240 )); then
      log_warn "Timeout aguardando service kubelet OK em ${ip}."
      break
    fi
    sleep 3
    waited=$((waited + 3))
  done

  if is_control_plane_vm "${vm}"; then
    wait_for_port "${ip}" 6443 "Kubernetes API Server (${vm})" 180
  fi

  {
    echo "=== talosctl version (${ip}) — $(date -Is) ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${ip}" --nodes "${ip}" version 2>&1 || true
    echo ""
    echo "=== talosctl service ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${ip}" --nodes "${ip}" service 2>&1 || true
  } > "${node_dir}/talos_post_reboot_status.log"

  talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${ip}" --nodes "${ip}" dmesg 2>&1 > "${node_dir}/talos_dmesg.log" || true
  talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${ip}" --nodes "${ip}" logs kubelet --tail 100 2>&1 > "${node_dir}/talos_logs_kubelet.log" || true

  log_info "Executando kubectl uncordon '${k8s_node}'..."
  kubectl uncordon "${k8s_node}"
  CURRENT_DRAINED_NODE=""

  local ready_wait=0
  while true; do
    local st
    st=$(kubectl get node "${k8s_node}" --no-headers 2>/dev/null | awk '{print $2}' || true)
    if [[ "${st}" == "Ready" ]]; then
      log_ok "Nó '${k8s_node}' voltou para Ready!"
      break
    fi
    if (( ready_wait >= 180 )); then
      log_warn "Nó '${k8s_node}' ainda está '${st:-desconhecido}' após 180s."
      break
    fi
    sleep 3
    ready_wait=$((ready_wait + 3))
  done
}

perform_talos_rollback_on_node() {
  local vm="$1"
  local ip="$2"
  local k8s_node="$3"
  local node_dir="$4"

  log_step "Executando ROLLBACK do Talos no nó '${vm}' (${ip} / ${k8s_node})"
  local pre_ver post_ver
  pre_ver=$(get_node_talos_version "${ip}")

  drain_node_safe "${k8s_node}" "${vm}" "${node_dir}"

  log_info "Chamando talosctl rollback --nodes ${ip}..."
  if talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${ip}" --nodes "${ip}" rollback 2>&1 | tee "${node_dir}/talos_rollback.log"; then
    log_ok "Comando talosctl rollback enviado para ${ip}."
  else
    log_error "Falha no talosctl rollback em ${ip}. Verifique ${node_dir}/talos_rollback.log."
    kubectl uncordon "${k8s_node}" || true
    CURRENT_DRAINED_NODE=""
    return 1
  fi

  uncordon_and_verify_node "${k8s_node}" "${ip}" "${vm}" "${node_dir}"
  post_ver=$(get_node_talos_version "${ip}")

  log_ok "Rollback concluído em '${vm}': ${pre_ver} -> ${post_ver}"
}

perform_talos_upgrade_on_node() {
  local vm="$1"
  local ip="$2"
  local k8s_node="$3"
  local node_dir="$4"
  local pre_ver="$5"

  drain_node_safe "${k8s_node}" "${vm}" "${node_dir}"

  if [[ "${RESET_NAT}" == "true" ]]; then
    reset_vm_nat_link "${vm}"
  fi

  local upgrade_ok="false"
  while true; do
    log_step "Executando talosctl upgrade em '${vm}' (${ip}) para ${TARGET_IMAGE}"
    if talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${ip}" --nodes "${ip}" \
         upgrade --image "${TARGET_IMAGE}" --drain=false --reboot-mode="${REBOOT_MODE}" --wait 2>&1 | tee "${node_dir}/talos_upgrade.log"; then
      upgrade_ok="true"
      break
    fi

    log_error "Falha ao executar talosctl upgrade em '${vm}' (${ip})."
    echo "Opções após falha:"
    echo "  [r] Resetar link NAT da VM (setlinkstate1 off/on) e tentar novamente"
    echo "  [p] Fazer uncordon e pular este nó"
    echo "  [a] Abortar execução"
    local retry_choice
    printf "Escolha [r/p/a]: "
    if ! IFS= read -r retry_choice; then
      retry_choice="a"
    fi
    case "${retry_choice}" in
      r|R)
        reset_vm_nat_link "${vm}"
        ;;
      p|P)
        kubectl uncordon "${k8s_node}" || true
        CURRENT_DRAINED_NODE=""
        return 2
        ;;
      *)
        kubectl uncordon "${k8s_node}" || true
        CURRENT_DRAINED_NODE=""
        return 1
        ;;
    esac
  done

  if [[ "${upgrade_ok}" == "true" ]]; then
    uncordon_and_verify_node "${k8s_node}" "${ip}" "${vm}" "${node_dir}"
    local post_ver
    post_ver=$(get_node_talos_version "${ip}")
    log_ok "Upgrade imutável concluído em '${vm}': ${pre_ver} -> ${post_ver}"
  fi
}

# ------------------------------------------------------------------------------
# Fluxo de rollback direto via --rollback <vm|ip>
# ------------------------------------------------------------------------------
run_direct_rollback() {
  local vm="" ip="" k8s_node=""
  if [[ "${ROLLBACK_TARGET}" =~ ^192\.168\. ]]; then
    ip="${ROLLBACK_TARGET}"
    vm=$(get_vm_for_ip "${ip}" || echo "${ip}")
  else
    vm="${ROLLBACK_TARGET}"
    if ! ip=$(get_ip_for_vm "${vm}"); then
      log_error "Nó/VM '${ROLLBACK_TARGET}' não encontrado no cenário '${MODE}'."
      exit 1
    fi
  fi

  k8s_node=$(get_k8s_node_by_ip "${ip}")
  if [[ -z "${k8s_node}" ]]; then
    log_error "Não foi possível mapear '${ip}' para um nó Kubernetes."
    exit 1
  fi

  local pre_ver post_ver node_dir
  pre_ver=$(get_node_talos_version "${ip}")
  node_dir="${OUT_DIR}/nodes/${vm}"
  mkdir -p "${node_dir}"

  perform_talos_rollback_on_node "${vm}" "${ip}" "${k8s_node}" "${node_dir}"
  post_ver=$(get_node_talos_version "${ip}")
  NODE_REPORT_ROWS+="| \`${vm}\` | \`${ip}\` | \`${k8s_node}\` | \`${pre_ver}\` | \`${post_ver}\` | Rollback executado |"$'\n'
}

# ------------------------------------------------------------------------------
# Rolling upgrade nó a nó com pausa de confirmação após cada nó
# ------------------------------------------------------------------------------
run_rolling_talos_upgrade() {
  build_ordered_upgrade_queue

  local upgraded_any="false"
  local i vm ip k8s_node pre_ver post_ver node_dir rc

  for i in "${!ORDERED_UPGRADE_VMS[@]}"; do
    vm="${ORDERED_UPGRADE_VMS[$i]}"
    ip="${ORDERED_UPGRADE_IPS[$i]}"
    k8s_node=$(get_k8s_node_by_ip "${ip}")

    if [[ -z "${k8s_node}" ]]; then
      log_warn "VM '${vm}' (${ip}) não mapeada no Kubernetes. Pulando."
      NODE_REPORT_ROWS+="| \`${vm}\` | \`${ip}\` | N/A | N/A | N/A | Pulado (nó ausente no K8s) |"$'\n'
      continue
    fi

    pre_ver=$(get_node_talos_version "${ip}")
    pre_ver="${pre_ver:-indisponivel}"

    if [[ "${pre_ver}" == "${TARGET_TALOS_VERSION}" && "${FORCE_TALOS}" != "true" ]]; then
      log_ok "Nó '${vm}' (${ip}) já está em ${TARGET_TALOS_VERSION}. Pulando (use --force-talos para forçar)."
      NODE_REPORT_ROWS+="| \`${vm}\` | \`${ip}\` | \`${k8s_node}\` | \`${pre_ver}\` | \`${pre_ver}\` | Já na versão alvo |"$'\n'
      continue
    fi

    node_dir="${OUT_DIR}/nodes/${vm}"
    mkdir -p "${node_dir}"

    log_step "Nó $((i + 1))/${#ORDERED_UPGRADE_VMS[@]}: '${vm}' (${ip} / ${k8s_node}) — Talos atual: ${pre_ver}"

    rc=0
    perform_talos_upgrade_on_node "${vm}" "${ip}" "${k8s_node}" "${node_dir}" "${pre_ver}" || rc=$?
    if (( rc == 2 )); then
      NODE_REPORT_ROWS+="| \`${vm}\` | \`${ip}\` | \`${k8s_node}\` | \`${pre_ver}\` | \`${pre_ver}\` | Pulado pelo usuário após falha |"$'\n'
      continue
    elif (( rc != 0 )); then
      exit 1
    fi

    upgraded_any="true"
    post_ver=$(get_node_talos_version "${ip}")

    if [[ "${MODE}" == "ha" ]]; then
      log_info "Validando saúde do cluster após atualização de '${vm}'..."
      talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${BOOTSTRAP_IP}" --nodes "${BOOTSTRAP_IP}" \
        health --wait-timeout 3m || log_warn "talosctl health reportou aviso; verifique antes de continuar."
    fi

    if [[ "${MONITOR_ENABLED}" == "true" ]]; then
      compute_monitor_stats
      log_info "Monitor 0 downtime até aqui: ${MON_OK}/${MON_TOTAL} HTTP 200 (falhas: ${MON_FAIL})."
    fi

    # Sempre pausa após o 1º nó (e entre nós) pedindo decisão ao usuário:
    # continuar com o restante, fazer rollback deste nó ou parar aqui.
    local node_action="Upgrade concluído"
    while true; do
      echo ""
      echo "----------------------------------------------------------------------"
      echo " Nó '${vm}' (${k8s_node}) atualizado: ${pre_ver} -> ${post_ver}"
      echo " O que deseja fazer agora?"
      echo "   [c] Continuar para o próximo nó da fila"
      echo "   [r] Fazer ROLLBACK deste nó (${vm} -> voltar para versão anterior)"
      echo "   [s] Parar aqui (manter o estado atual e gerar relatório)"
      echo "----------------------------------------------------------------------"
      local user_opt
      printf "Escolha [c/r/s]: "
      if ! IFS= read -r user_opt; then
        user_opt="s"
      fi

      case "${user_opt}" in
        r|R)
          perform_talos_rollback_on_node "${vm}" "${ip}" "${k8s_node}" "${node_dir}"
          post_ver=$(get_node_talos_version "${ip}")
          node_action="Upgrade + Rollback (${pre_ver} -> ${TARGET_TALOS_VERSION} -> ${post_ver})"
          ;;
        c|C)
          NODE_REPORT_ROWS+="| \`${vm}\` | \`${ip}\` | \`${k8s_node}\` | \`${pre_ver}\` | \`${post_ver}\` | ${node_action} |"$'\n'
          break
          ;;
        s|S)
          NODE_REPORT_ROWS+="| \`${vm}\` | \`${ip}\` | \`${k8s_node}\` | \`${pre_ver}\` | \`${post_ver}\` | ${node_action} (encerrado pelo usuário) |"$'\n'
          log_info "Encerrando ciclo de upgrades conforme solicitado pelo usuário."
          return 0
          ;;
        *)
          log_warn "Opção inválida '${user_opt}'. Digite c, r ou s."
          ;;
      esac
    done
  done

  if [[ "${upgraded_any}" != "true" ]]; then
    log_info "Nenhum nó precisou de upgrade de Talos nesta execução."
  fi
}

generate_markdown_report() {
  log_step "Gerando relatório consolidado em Markdown (${OUT_DIR}/resumo_tarefa4.md)"

  local report_file="${OUT_DIR}/resumo_tarefa4.md"
  local final_nodes
  final_nodes=$(kubectl get nodes -o wide 2>&1 || true)

  local monitor_block=""
  if [[ -n "${MONITOR_LOG}" && -f "${MONITOR_LOG}" ]]; then
    monitor_block=$(tail -n 15 "${MONITOR_LOG}" || true)
  fi

  cat > "${report_file}" <<EOF
# Relatório da Tarefa 4 — Manutenção, Upgrades e Imutabilidade do SO

- **Data da execução:** $(date -Is)
- **Cenário:** \`${MODE}\` (\`${CLUSTER_NAME}\`)
- **Upgrade Kubernetes (\`v${TARGET_K8S_VERSION}\`):** ${K8S_UPGRADE_STATUS}
- **Imagem Talos alvo:** \`${TARGET_IMAGE}\`
- **Diretório de evidências:** \`${OUT_DIR}\`

---

## 1. Validação de Zero Downtime (Processo \`curl\` em Loop)

| Métrica | Resultado |
|---|---|
| **Endpoint monitorado** | \`${MONITOR_URL:-Desativado}\` |
| **Total de requisições** | \`${MON_TOTAL}\` |
| **Respostas \`HTTP 200\`** | \`${MON_OK}\` |
| **Falhas** | \`${MON_FAIL}\` |
| **Disponibilidade** | \`${MON_AVAIL}\` |
| **Zero Downtime** | **${ZERO_DOWNTIME}** |

### Últimas requisições registradas (\`downtime_monitor.log\`)
\`\`\`text
${monitor_block:-(monitoramento HTTP não estava ativo nesta execução)}
\`\`\`

---

## 2. Resultado por Nó (Talos Linux)

| VM | IP | Nó Kubernetes | Talos Antes | Talos Depois | Ação |
|---|---|---|---|---|---|
${NODE_REPORT_ROWS}
---

## 3. Estado Final dos Nós (\`kubectl get nodes -o wide\`)

\`\`\`text
${final_nodes}
\`\`\`
EOF

  log_ok "Relatório gerado: ${report_file}"
}

main() {
  parse_args "$@"
  check_prerequisites curl
  detect_or_validate_scenario
  ensure_cluster_accessible

  TARGET_IMAGE="${CUSTOM_IMAGE:-$(get_default_talos_installer_image "${TARGET_TALOS_VERSION}")}"

  if [[ -z "${OUT_DIR}" ]]; then
    OUT_DIR="${SCRIPT_DIR}/logs/${MODE}-$(date +%Y%m%d-%H%M%S)"
  fi
  mkdir -p "${OUT_DIR}/nodes"

  start_downtime_monitor

  if [[ -n "${ROLLBACK_TARGET}" ]]; then
    run_direct_rollback
  else
    run_kubernetes_upgrade
    run_rolling_talos_upgrade
  fi

  stop_downtime_monitor
  generate_markdown_report

  cat <<EOF

======================================================================
 Execução da Tarefa 4 concluída! (Cenário: ${MODE})
======================================================================
 Kubernetes:         ${K8S_UPGRADE_STATUS}
 Zero Downtime:      ${ZERO_DOWNTIME} (${MON_AVAIL})
 Relatório Markdown: ${OUT_DIR}/resumo_tarefa4.md
 Logs detalhados:    ${OUT_DIR}/
======================================================================
EOF
}

main "$@"
