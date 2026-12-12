#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# tarefa1/exec_tarefa.sh — Tarefa 1: Simulação de falha, coleta de logs/métricas
# e restauração do cenário (Single-Node ou High Availability)
#
# Etapas executadas:
#   1. Valida o cenário ativo (single ou ha) e o Deployment nginx-web (3 réplicas)
#   2. Coleta baseline pré-falha (kubectl + talosctl containers/stats/service)
#      e cronometra self-healing de Pod (kubectl delete pod)
#   3. Seleciona um nó com Pods nginx-web e simula falha abrupta (VBoxManage poweroff)
#   4. Inspeciona estado pós-falha (NotReady, eviction/reagendamento, logs/métricas)
#   5. Liga a VM derrubada novamente (restaurando o cenário padrão)
#   6. Inspeciona pós-recuperação (talosctl logs, dmesg, containers, stats, service)
#   7. Grava logs estruturados e relatório resumo_metricas.md em tarefa1/logs/
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common_tarefa.sh
source "${SCRIPT_DIR}/common_tarefa.sh"

DEPLOYMENT_NAME="nginx-web"
NAMESPACE="${NAMESPACE:-default}"
TARGET_VM_ARG=""
SKIP_POD_TEST="false"
EVICTION_TIMEOUT="${EVICTION_TIMEOUT:-420}"
RECOVERY_TIMEOUT="${RECOVERY_TIMEOUT:-300}"
OUT_DIR=""

# Estado de execução / restauração
VM_STOPPED_BY_SCRIPT="false"
TARGET_VM=""
TARGET_IP=""
TARGET_NODE=""
TARGET_IS_CP="false"
SURVIVOR_CP_VM=""
SURVIVOR_CP_IP=""
SURVIVOR_WORKER_VM=""
SURVIVOR_WORKER_IP=""
DESIRED_REPLICAS="3"
TEMP_KUBECONFIG=""

# Métricas cronometradas
POD_HEAL_SECONDS="N/A"
NODE_NOTREADY_SECONDS="N/A"
EVICTION_HEAL_SECONDS="N/A"
TOTAL_HA_HEAL_SECONDS="N/A"
TALOS_KUBELET_BOOT_SECONDS="N/A"
NODE_READY_SECONDS="N/A"
CLUSTER_RECOVER_SECONDS="N/A"
HA_RESCHEDULED_OK="N/A"

usage() {
  cat <<EOF
Uso: $(basename "$0") [opções]

Executa a simulação de falha da Tarefa 1, grava métricas e logs no diretório
tarefa1/logs/ e restaura a VM desligada ao final.

Opções:
  -m, --mode <single|ha>        Cenário alvo (se omitido, detecta automaticamente)
  -n, --namespace <ns>          Namespace do Deployment '${DEPLOYMENT_NAME}' (padrão: default)
      --target-vm <nome>        Nome exato da VM a derrubar (padrão: seleção automática)
      --skip-pod-test           Pula o micro-teste inicial de self-healing via delete pod
      --eviction-timeout <seg>  Timeout para reagendamento no modo HA (padrão: 420)
      --recovery-timeout <seg>  Timeout para recuperação da VM religada (padrão: 300)
      --out-dir <dir>           Diretório de saída dos logs/relatório
      --gui                     Religa a VM derrubada com interface gráfica
      --headless                Religa a VM derrubada em modo headless (padrão)
  -h, --help                    Exibe esta ajuda

Exemplos:
  ./$(basename "$0")
  ./$(basename "$0") --mode ha --eviction-timeout 420
  ./$(basename "$0") --mode single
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
      --target-vm)
        TARGET_VM_ARG="${2:?Faltou nome para --target-vm}"
        shift 2
        ;;
      --skip-pod-test)
        SKIP_POD_TEST="true"
        shift
        ;;
      --eviction-timeout)
        EVICTION_TIMEOUT="${2:?Faltou valor para --eviction-timeout}"
        shift 2
        ;;
      --recovery-timeout)
        RECOVERY_TIMEOUT="${2:?Faltou valor para --recovery-timeout}"
        shift 2
        ;;
      --out-dir)
        OUT_DIR="${2:?Faltou caminho para --out-dir}"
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

# Garante restauração caso o script seja interrompido enquanto a VM está desligada
cleanup_on_exit() {
  local exit_code=$?
  if [[ -n "${TEMP_KUBECONFIG}" && -f "${TEMP_KUBECONFIG}" ]]; then
    rm -f "${TEMP_KUBECONFIG}"
  fi

  if [[ "${VM_STOPPED_BY_SCRIPT}" == "true" && -n "${TARGET_VM}" ]]; then
    if vm_exists "${TARGET_VM}" && ! vm_is_running "${TARGET_VM}"; then
      log_warn "Interrupção detectada com a VM '${TARGET_VM}' desligada. Religando para restaurar o cenário..."
      VBoxManage startvm "${TARGET_VM}" --type "${VM_START_TYPE}" >/dev/null 2>&1 || true
    fi
  fi

  exit "${exit_code}"
}

trap cleanup_on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Verifica se o Deployment nginx-web existe e possui réplicas prontas
validate_workload_ready() {
  log_step "Validando Deployment '${DEPLOYMENT_NAME}' no namespace '${NAMESPACE}'"

  if ! kubectl get deployment "${DEPLOYMENT_NAME}" -n "${NAMESPACE}" >/dev/null 2>&1; then
    log_error "Deployment '${DEPLOYMENT_NAME}' não encontrado no namespace '${NAMESPACE}'."
    log_info "Execute primeiro: ${SCRIPT_DIR}/setup_tarefa.sh --mode ${MODE} --namespace ${NAMESPACE}"
    exit 1
  fi

  DESIRED_REPLICAS=$(kubectl get deployment "${DEPLOYMENT_NAME}" -n "${NAMESPACE}" -o jsonpath='{.spec.replicas}')
  DESIRED_REPLICAS="${DESIRED_REPLICAS:-1}"

  local ready_replicas
  ready_replicas=$(kubectl get deployment "${DEPLOYMENT_NAME}" -n "${NAMESPACE}" -o jsonpath='{.status.readyReplicas}')
  ready_replicas="${ready_replicas:-0}"

  if (( ready_replicas < DESIRED_REPLICAS )); then
    log_warn "Deployment está com ${ready_replicas}/${DESIRED_REPLICAS} réplicas Ready. Aguardando estabilizar..."
    kubectl rollout status "deployment/${DEPLOYMENT_NAME}" -n "${NAMESPACE}" --timeout=120s
    ready_replicas=$(kubectl get deployment "${DEPLOYMENT_NAME}" -n "${NAMESPACE}" -o jsonpath='{.status.readyReplicas}')
    ready_replicas="${ready_replicas:-0}"
  fi

  log_ok "Deployment '${DEPLOYMENT_NAME}' operacional (${ready_replicas}/${DESIRED_REPLICAS} réplicas Ready)."
}

count_ready_nginx_pods() {
  kubectl --request-timeout=5s get pods -n "${NAMESPACE}" -l app=nginx-web --no-headers 2>/dev/null \
    | awk '$3 == "Running" {split($2, a, "/"); if (a[1] == a[2] && a[1] > 0) c++} END {print c+0}' || echo 0
}

# Micro-teste de self-healing em nível de Pod (antes da escolha definitiva do nó alvo)
run_pod_self_healing_test() {
  if [[ "${SKIP_POD_TEST}" == "true" ]]; then
    log_info "Micro-teste de self-healing de Pod ignorado (--skip-pod-test)."
    return 0
  fi

  log_step "Teste rápido de Self-Healing em nível de Pod (kubectl delete pod)"
  local sample_pod
  sample_pod=$(kubectl get pods -n "${NAMESPACE}" -l app=nginx-web --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)

  if [[ -z "${sample_pod}" ]]; then
    log_warn "Nenhum Pod Running encontrado para o micro-teste de Pod."
    return 0
  fi

  local logfile="${OUT_DIR}/01_pre_falha/pod_self_healing.log"
  local t0 t1 ready_now
  t0=$(date +%s)

  {
    echo "=== Teste de Self-Healing em nível de Pod ==="
    echo "Timestamp início: $(date -Is)"
    echo "Pod removido:     ${sample_pod}"
    kubectl get pods -n "${NAMESPACE}" -l app=nginx-web -o wide
    echo ""
    echo "Executando: kubectl delete pod ${sample_pod} -n ${NAMESPACE} --wait=false"
  } > "${logfile}"

  kubectl delete pod "${sample_pod}" -n "${NAMESPACE}" --wait=false >> "${logfile}" 2>&1

  while true; do
    # Garante que o pod antigo saiu ou está terminando e que já há DESIRED_REPLICAS novos pods 1/1 Running
    ready_now=$(kubectl get pods -n "${NAMESPACE}" -l app=nginx-web --no-headers 2>/dev/null \
      | awk -v old="${sample_pod}" '$1 != old && $3 == "Running" {split($2, a, "/"); if (a[1] == a[2] && a[1] > 0) c++} END {print c+0}' || echo 0)

    if (( ready_now >= DESIRED_REPLICAS )); then
      t1=$(date +%s)
      POD_HEAL_SECONDS=$((t1 - t0))
      break
    fi

    if (( $(date +%s) - t0 >= 120 )); then
      POD_HEAL_SECONDS=">120"
      log_warn "Timeout aguardando recriação completa após delete pod."
      break
    fi
    sleep 1
  done

  {
    echo ""
    echo "Timestamp fim:    $(date -Is)"
    echo "Tempo de self-healing do Pod: ${POD_HEAL_SECONDS}s"
    kubectl get pods -n "${NAMESPACE}" -l app=nginx-web -o wide
  } >> "${logfile}"

  log_ok "Self-healing de Pod concluído em ${POD_HEAL_SECONDS}s."
}

# Seleciona a VM alvo (possuindo Pods Nginx) e nós sobreviventes (em HA)
select_target_and_survivors() {
  log_step "Selecionando nó/VM alvo para simulação de falha"

  if [[ -n "${TARGET_VM_ARG}" ]]; then
    if ! TARGET_IP=$(get_ip_for_vm "${TARGET_VM_ARG}"); then
      log_error "VM '${TARGET_VM_ARG}' não pertence ao cenário '${MODE}' (${ALL_VMS[*]})."
      exit 1
    fi
    if ! vm_is_running "${TARGET_VM_ARG}"; then
      log_error "VM '${TARGET_VM_ARG}' não está em execução."
      exit 1
    fi
    TARGET_VM="${TARGET_VM_ARG}"
    TARGET_NODE=$(get_k8s_node_by_ip "${TARGET_IP}")
    if [[ -z "${TARGET_NODE}" ]]; then
      log_error "Não foi possível mapear o IP ${TARGET_IP} (${TARGET_VM}) para um nó Kubernetes."
      exit 1
    fi
    local pods_on_target
    pods_on_target=$(kubectl get pods -n "${NAMESPACE}" -l app=nginx-web --field-selector="spec.nodeName=${TARGET_NODE}" --no-headers 2>/dev/null | wc -l | tr -d ' ')
    if (( pods_on_target == 0 )); then
      log_warn "A VM escolhida manualmente (${TARGET_VM} / ${TARGET_NODE}) não possui Pods '${DEPLOYMENT_NAME}' no momento."
    fi
  elif [[ "${MODE}" == "single" ]]; then
    TARGET_VM="${SINGLE_VM_NAME}"
    TARGET_IP="${SINGLE_VM_IP}"
    TARGET_NODE=$(get_k8s_node_by_ip "${TARGET_IP}")
  else
    # Em HA: prioriza Workers em execução que possuam Pods nginx-web
    local pod_ips
    pod_ips=$(kubectl get pods -n "${NAMESPACE}" -l app=nginx-web -o jsonpath='{range .items[*]}{.status.hostIP}{"\n"}{end}' | sort -u)

    local ip vm node
    for ip in "${WORKER_IPS[@]}"; do
      if echo "${pod_ips}" | grep -qx "${ip}"; then
        vm=$(get_vm_for_ip "${ip}")
        if vm_is_running "${vm}"; then
          TARGET_VM="${vm}"
          TARGET_IP="${ip}"
          TARGET_NODE=$(get_k8s_node_by_ip "${ip}")
          break
        fi
      fi
    done

    # Fallback: se os Pods estiverem em Control Planes, escolhe um CP não-bootstrap primeiro
    if [[ -z "${TARGET_VM}" ]]; then
      local cp_order=("${CP_IPS[@]:1}" "${CP_IPS[0]}")
      for ip in "${cp_order[@]}"; do
        if echo "${pod_ips}" | grep -qx "${ip}"; then
          vm=$(get_vm_for_ip "${ip}")
          if vm_is_running "${vm}"; then
            TARGET_VM="${vm}"
            TARGET_IP="${ip}"
            TARGET_NODE=$(get_k8s_node_by_ip "${ip}")
            break
          fi
        fi
      done
    fi
  fi

  if [[ -z "${TARGET_VM}" || -z "${TARGET_NODE}" ]]; then
    log_error "Não foi possível identificar uma VM ativa com Pods '${DEPLOYMENT_NAME}'."
    kubectl get pods -n "${NAMESPACE}" -l app=nginx-web -o wide || true
    exit 1
  fi

  if is_control_plane_vm "${TARGET_VM}"; then
    TARGET_IS_CP="true"
  else
    TARGET_IS_CP="false"
  fi

  # Identifica nós sobreviventes (para cenário HA)
  local idx
  for idx in "${!CP_IPS[@]}"; do
    if [[ "${CP_IPS[$idx]}" != "${TARGET_IP}" ]] && vm_is_running "${CP_NAMES[$idx]}"; then
      SURVIVOR_CP_IP="${CP_IPS[$idx]}"
      SURVIVOR_CP_VM="${CP_NAMES[$idx]}"
      break
    fi
  done

  for idx in "${!WORKER_IPS[@]}"; do
    if [[ "${WORKER_IPS[$idx]}" != "${TARGET_IP}" ]] && vm_is_running "${WORKER_NAMES[$idx]}"; then
      SURVIVOR_WORKER_IP="${WORKER_IPS[$idx]}"
      SURVIVOR_WORKER_VM="${WORKER_NAMES[$idx]}"
      break
    fi
  done

  # Se em HA o alvo for o próprio endpoint padrão do kubeconfig, prepara cópia temporária
  # apontando para o Control Plane sobrevivente para continuar consultando a API na falha
  if [[ "${MODE}" == "ha" && "${TARGET_IP}" == "${CLUSTER_ENDPOINT_IP}" && -n "${SURVIVOR_CP_IP}" ]]; then
    TEMP_KUBECONFIG="${OUT_DIR}/.kubeconfig.survivor"
    cp "${KUBECONFIG_PATH}" "${TEMP_KUBECONFIG}"
    local k8s_cluster_name
    k8s_cluster_name=$(kubectl --kubeconfig "${TEMP_KUBECONFIG}" config view --minify -o jsonpath='{.clusters[0].name}')
    kubectl --kubeconfig "${TEMP_KUBECONFIG}" config set-cluster "${k8s_cluster_name}" --server="https://${SURVIVOR_CP_IP}:6443" >/dev/null
    log_warn "Alvo (${TARGET_VM}) é o endpoint padrão do kubeconfig. Usando CP sobrevivente ${SURVIVOR_CP_IP} durante a queda."
  fi

  log_ok "Alvo selecionado: VM=${TARGET_VM} | IP=${TARGET_IP} | Node K8s=${TARGET_NODE} (ControlPlane=${TARGET_IS_CP})"
  if [[ "${MODE}" == "ha" ]]; then
    log_info "Sobreviventes para inspeção: CP=${SURVIVOR_CP_VM:-N/A} (${SURVIVOR_CP_IP:-N/A}), Worker=${SURVIVOR_WORKER_VM:-N/A} (${SURVIVOR_WORKER_IP:-N/A})"
    if [[ -z "${SURVIVOR_WORKER_IP}" ]]; then
      log_warn "Nenhum outro Worker está ativo no momento! Sem outro Worker Ready (ou sem remoção de taint dos CPs), os Pods não poderão ser reagendados durante a queda."
      log_info "Dica: execute '../start.sh --mode ha' antes para garantir todos os Workers ativos."
    fi
  fi
}

# Helper para executar comandos kubectl usando endpoint ativo durante eventual queda do CP1
run_kubectl_live() {
  if [[ "${VM_STOPPED_BY_SCRIPT}" == "true" && -n "${TEMP_KUBECONFIG}" && -f "${TEMP_KUBECONFIG}" ]]; then
    kubectl --kubeconfig "${TEMP_KUBECONFIG}" "$@"
  else
    kubectl "$@"
  fi
}

# Coleta padronizada de métricas e estado via talosctl em um nó
collect_node_talos_snapshot() {
  local node_ip="$1"
  local dest_dir="$2"
  local prefix="$3"
  local include_logs="${4:-false}"
  local include_etcd="${5:-false}"

  {
    echo "=== talosctl containers --namespace cri (${node_ip}) — $(date -Is) ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" containers --namespace cri 2>&1 || true
  } > "${dest_dir}/${prefix}talos_containers_cri.log"

  {
    echo "=== talosctl containers --namespace system (${node_ip}) — $(date -Is) ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" containers --namespace system 2>&1 || true
  } > "${dest_dir}/${prefix}talos_containers_system.log"

  {
    echo "=== talosctl stats --namespace cri (${node_ip}) — $(date -Is) ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" stats --namespace cri 2>&1 || true
  } > "${dest_dir}/${prefix}talos_stats_cri.log"

  {
    echo "=== talosctl service (${node_ip}) — $(date -Is) ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" service 2>&1 || true
    echo ""
    echo "=== talosctl service kubelet ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" service kubelet 2>&1 || true
    echo ""
    echo "=== talosctl service cri ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" service cri 2>&1 || true
    if [[ "${include_etcd}" == "true" ]]; then
      echo ""
      echo "=== talosctl service etcd ==="
      talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" service etcd 2>&1 || true
    fi
  } > "${dest_dir}/${prefix}talos_service.log"

  {
    echo "=== talosctl memory (${node_ip}) — $(date -Is) ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" memory 2>&1 || true
    echo ""
    echo "=== talosctl processes --sort rss (top 20) ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" processes --sort rss 2>&1 | head -n 22 || true
  } > "${dest_dir}/${prefix}talos_memory_processes.log"

  if [[ "${include_logs}" == "true" ]]; then
    {
      echo "=== talosctl logs kubelet --tail 250 (${node_ip}) — $(date -Is) ==="
      talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" logs kubelet --tail 250 2>&1 || true
    } > "${dest_dir}/${prefix}talos_logs_kubelet.log"

    {
      echo "=== talosctl logs cri --tail 250 (${node_ip}) — $(date -Is) ==="
      talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" logs cri --tail 250 2>&1 || true
    } > "${dest_dir}/${prefix}talos_logs_cri.log"

    {
      echo "=== talosctl logs controller-runtime --tail 250 (${node_ip}) — $(date -Is) ==="
      talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" logs controller-runtime --tail 250 2>&1 || true
    } > "${dest_dir}/${prefix}talos_logs_controller_runtime.log"

    {
      echo "=== talosctl dmesg (${node_ip}) — $(date -Is) ==="
      talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" dmesg 2>&1 || true
    } > "${dest_dir}/${prefix}talos_dmesg.log"
  fi
}

collect_k8s_snapshot() {
  local dest_dir="$1"
  local include_events="${2:-false}"

  {
    echo "=== kubectl get nodes -o wide — $(date -Is) ==="
    run_kubectl_live --request-timeout=10s get nodes -o wide 2>&1 || true
    echo ""
    echo "=== kubectl get deployment,replicaset,pods -n ${NAMESPACE} -l app=nginx-web -o wide ==="
    run_kubectl_live --request-timeout=10s get deployment,replicaset,pods -n "${NAMESPACE}" -l app=nginx-web -o wide 2>&1 || true
    echo ""
    echo "=== kubectl describe deployment ${DEPLOYMENT_NAME} -n ${NAMESPACE} ==="
    run_kubectl_live --request-timeout=10s describe deployment "${DEPLOYMENT_NAME}" -n "${NAMESPACE}" 2>&1 || true
  } > "${dest_dir}/k8s_nodes_pods.log"

  if [[ "${include_events}" == "true" ]]; then
    {
      echo "=== kubectl get events -n ${NAMESPACE} --sort-by=.lastTimestamp — $(date -Is) ==="
      run_kubectl_live --request-timeout=10s get events -n "${NAMESPACE}" --sort-by=.lastTimestamp 2>&1 || true
    } > "${dest_dir}/k8s_events.log"
  fi
}

# ------------------------------------------------------------------------------
# Fase 1: Baseline pré-falha
# ------------------------------------------------------------------------------
collect_pre_failure_baseline() {
  log_step "Coletando baseline pré-falha em ${OUT_DIR}/01_pre_falha"
  collect_k8s_snapshot "${OUT_DIR}/01_pre_falha" "false"
  collect_node_talos_snapshot "${TARGET_IP}" "${OUT_DIR}/01_pre_falha" "" "false" "${TARGET_IS_CP}"
  log_ok "Baseline pré-falha salvo."
}

# ------------------------------------------------------------------------------
# Fase 2: Simulação da falha (poweroff da VM) + inspeção pós-falha
# ------------------------------------------------------------------------------
simulate_failure_and_inspect() {
  log_step "Simulando falha abrupta na VM '${TARGET_VM}' (${TARGET_IP} / ${TARGET_NODE})"

  local fail_start_ts now elapsed last_log=0
  fail_start_ts=$(date +%s)

  VBoxManage controlvm "${TARGET_VM}" poweroff >/dev/null
  VM_STOPPED_BY_SCRIPT="true"
  log_warn "VM '${TARGET_VM}' desligada abruptamente (poweroff) às $(date -Is)."

  if [[ "${MODE}" == "single" ]]; then
    log_info "Cenário Single-Node: validando indisponibilidade esperada durante a queda..."
    sleep 5
    {
      echo "=== Verificação de indisponibilidade Single-Node — $(date -Is) ==="
      echo "VM alvo: ${TARGET_VM}"
      VBoxManage showvminfo "${TARGET_VM}" --machinereadable | grep -E "^VMState=" || true
      echo ""
      echo "Teste TCP porta 50000 (Talos API):"
      nc -vz -w 3 "${TARGET_IP}" 50000 2>&1 || true
      echo ""
      echo "Teste TCP porta 6443 (Kubernetes API):"
      nc -vz -w 3 "${TARGET_IP}" 6443 2>&1 || true
      echo ""
      echo "Teste kubectl get nodes (esperado timeout/recusa no Single-Node):"
      kubectl --request-timeout=5s get nodes 2>&1 || true
    } > "${OUT_DIR}/02_pos_falha/single_node_outage.log"
    log_ok "Evidências da queda Single-Node gravadas em 02_pos_falha/single_node_outage.log."
    return 0
  fi

  # Cenário HA: aguardar nó ser marcado como NotReady
  log_info "Aguardando Kubernetes detectar falha e marcar '${TARGET_NODE}' como NotReady..."
  local notready_ts=0
  while true; do
    local node_status
    node_status=$(run_kubectl_live --request-timeout=5s get node "${TARGET_NODE}" --no-headers 2>/dev/null | awk '{print $2}' || true)
    now=$(date +%s)
    elapsed=$((now - fail_start_ts))

    if [[ "${node_status}" == *"NotReady"* ]]; then
      notready_ts=${now}
      NODE_NOTREADY_SECONDS=$((notready_ts - fail_start_ts))
      log_ok "Nó '${TARGET_NODE}' detectado como ${node_status} após ${NODE_NOTREADY_SECONDS}s."
      break
    fi

    if (( elapsed >= 180 )); then
      NODE_NOTREADY_SECONDS=">180"
      log_warn "Timeout aguardando '${TARGET_NODE}' ficar NotReady."
      break
    fi
    if (( elapsed - last_log >= 15 )); then
      log_info "Status atual de '${TARGET_NODE}': ${node_status:-desconhecido} (${elapsed}s/180s)"
      last_log=${elapsed}
    fi
    sleep 3
  done

  # Aguardar eviction e reagendamento das réplicas em nós saudáveis
  log_info "Aguardando self-healing (eviction/reagendamento para ${DESIRED_REPLICAS}/${DESIRED_REPLICAS} em nós saudáveis, timeout: ${EVICTION_TIMEOUT}s)..."
  last_log=0
  local heal_start_ts=${notready_ts:-$fail_start_ts}
  while true; do
    local healthy_nginx
    healthy_nginx=$(run_kubectl_live --request-timeout=5s get pods -n "${NAMESPACE}" -l app=nginx-web \
      -o jsonpath='{range .items[*]}{.spec.nodeName}{"\t"}{.status.phase}{"\t"}{.status.containerStatuses[0].ready}{"\n"}{end}' 2>/dev/null \
      | awk -v dead="${TARGET_NODE}" '$1 != dead && $2 == "Running" && $3 == "true" {c++} END {print c+0}' || echo 0)

    now=$(date +%s)
    elapsed=$((now - fail_start_ts))

    if (( healthy_nginx >= DESIRED_REPLICAS )); then
      HA_RESCHEDULED_OK="Sim"
      TOTAL_HA_HEAL_SECONDS=$((now - fail_start_ts))
      if (( notready_ts > 0 )); then
        EVICTION_HEAL_SECONDS=$((now - notready_ts))
      else
        EVICTION_HEAL_SECONDS="${TOTAL_HA_HEAL_SECONDS}"
      fi
      log_ok "Self-healing concluído! ${healthy_nginx}/${DESIRED_REPLICAS} réplicas Running em nós saudáveis (após NotReady: ${EVICTION_HEAL_SECONDS}s | total desde poweroff: ${TOTAL_HA_HEAL_SECONDS}s)."
      break
    fi

    if (( elapsed >= EVICTION_TIMEOUT )); then
      HA_RESCHEDULED_OK="Não (timeout ${EVICTION_TIMEOUT}s)"
      EVICTION_HEAL_SECONDS=">${EVICTION_TIMEOUT}"
      TOTAL_HA_HEAL_SECONDS=">${EVICTION_TIMEOUT}"
      log_warn "Timeout de eviction (${EVICTION_TIMEOUT}s) atingido com ${healthy_nginx}/${DESIRED_REPLICAS} réplicas em nós saudáveis."
      break
    fi

    if (( elapsed - last_log >= 30 )); then
      log_info "Réplicas prontas em nós saudáveis: ${healthy_nginx}/${DESIRED_REPLICAS} (${elapsed}s/${EVICTION_TIMEOUT}s)"
      last_log=${elapsed}
    fi
    sleep 5
  done

  collect_k8s_snapshot "${OUT_DIR}/02_pos_falha" "true"

  if [[ -n "${SURVIVOR_CP_IP}" ]]; then
    log_info "Coletando logs/métricas do Control Plane sobrevivente (${SURVIVOR_CP_VM} / ${SURVIVOR_CP_IP})..."
    collect_node_talos_snapshot "${SURVIVOR_CP_IP}" "${OUT_DIR}/02_pos_falha" "survivor_cp_" "true" "true"
  fi
  if [[ -n "${SURVIVOR_WORKER_IP}" ]]; then
    log_info "Coletando logs/métricas do Worker sobrevivente (${SURVIVOR_WORKER_VM} / ${SURVIVOR_WORKER_IP})..."
    collect_node_talos_snapshot "${SURVIVOR_WORKER_IP}" "${OUT_DIR}/02_pos_falha" "survivor_worker_" "true" "false"
  fi

  log_ok "Inspeção pós-falha concluída e salva em ${OUT_DIR}/02_pos_falha."
}

# ------------------------------------------------------------------------------
# Fase 3: Restauração da VM e inspeção pós-recuperação
# ------------------------------------------------------------------------------
restore_vm_and_inspect() {
  log_step "Restaurando cenário: ligando VM '${TARGET_VM}' (${VM_START_TYPE})"

  local rec_start_ts now elapsed last_log=0
  rec_start_ts=$(date +%s)

  VBoxManage startvm "${TARGET_VM}" --type "${VM_START_TYPE}" >/dev/null
  VM_STOPPED_BY_SCRIPT="false"
  log_ok "VM '${TARGET_VM}' iniciada."

  wait_for_talos_authenticated "${TARGET_IP}" "${RECOVERY_TIMEOUT}" 5

  # Aguarda kubelet no Talos ficar Running + Health OK
  log_info "Aguardando serviço kubelet em ${TARGET_IP} atingir STATE=Running / HEALTH=OK..."
  while true; do
    local svc_out
    svc_out=$(talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${TARGET_IP}" --nodes "${TARGET_IP}" service kubelet 2>/dev/null || true)
    if echo "${svc_out}" | grep -q "STATE[[:space:]]*Running" && echo "${svc_out}" | grep -q "HEALTH[[:space:]]*OK"; then
      now=$(date +%s)
      TALOS_KUBELET_BOOT_SECONDS=$((now - rec_start_ts))
      log_ok "Talos + kubelet saudáveis em ${TARGET_IP} (${TALOS_KUBELET_BOOT_SECONDS}s)."
      break
    fi

    now=$(date +%s)
    elapsed=$((now - rec_start_ts))
    if (( elapsed >= RECOVERY_TIMEOUT )); then
      TALOS_KUBELET_BOOT_SECONDS=">${RECOVERY_TIMEOUT}"
      log_warn "Timeout aguardando service kubelet OK em ${TARGET_IP}."
      break
    fi
    sleep 3
  done

  if [[ "${MODE}" == "single" || "${TARGET_IS_CP}" == "true" ]]; then
    wait_for_port "${TARGET_IP}" 6443 "Kubernetes API Server (${TARGET_VM})" "${RECOVERY_TIMEOUT}"
  fi

  # Limpa kubeconfig temporário agora que o CP original voltou (se aplicável)
  if [[ -n "${TEMP_KUBECONFIG}" && -f "${TEMP_KUBECONFIG}" ]]; then
    rm -f "${TEMP_KUBECONFIG}"
    TEMP_KUBECONFIG=""
  fi

  # Aguarda nó Kubernetes voltar para Ready
  log_info "Aguardando nó '${TARGET_NODE}' voltar para Ready no Kubernetes..."
  last_log=0
  while true; do
    local node_status
    node_status=$(kubectl --request-timeout=5s get node "${TARGET_NODE}" --no-headers 2>/dev/null | awk '{print $2}' || true)
    now=$(date +%s)
    elapsed=$((now - rec_start_ts))

    if [[ "${node_status}" == "Ready" ]]; then
      NODE_READY_SECONDS=$((now - rec_start_ts))
      log_ok "Nó '${TARGET_NODE}' voltou para Ready em ${NODE_READY_SECONDS}s."
      break
    fi

    if (( elapsed >= RECOVERY_TIMEOUT )); then
      NODE_READY_SECONDS=">${RECOVERY_TIMEOUT}"
      log_warn "Timeout aguardando nó '${TARGET_NODE}' voltar para Ready."
      break
    fi
    if (( elapsed - last_log >= 15 )); then
      log_info "Aguardando '${TARGET_NODE}' Ready (atual: ${node_status:-aguardando})... (${elapsed}s/${RECOVERY_TIMEOUT}s)"
      last_log=${elapsed}
    fi
    sleep 3
  done

  # Aguarda Deployment ter DESIRED_REPLICAS Running
  log_info "Confirmando ${DESIRED_REPLICAS}/${DESIRED_REPLICAS} réplicas '${DEPLOYMENT_NAME}' Running..."
  while true; do
    local ready_now
    ready_now=$(count_ready_nginx_pods)
    now=$(date +%s)
    elapsed=$((now - rec_start_ts))

    if (( ready_now >= DESIRED_REPLICAS )); then
      CLUSTER_RECOVER_SECONDS=$((now - rec_start_ts))
      log_ok "Aplicação '${DEPLOYMENT_NAME}' com ${ready_now}/${DESIRED_REPLICAS} réplicas Running (${CLUSTER_RECOVER_SECONDS}s desde religamento)."
      break
    fi

    if (( elapsed >= RECOVERY_TIMEOUT )); then
      CLUSTER_RECOVER_SECONDS=">${RECOVERY_TIMEOUT}"
      log_warn "Timeout aguardando ${DESIRED_REPLICAS}/${DESIRED_REPLICAS} réplicas Running após recuperação."
      break
    fi
    sleep 3
  done

  log_step "Coletando logs, dmesg, containers, stats e services pós-recuperação em ${OUT_DIR}/03_pos_recuperacao"
  collect_k8s_snapshot "${OUT_DIR}/03_pos_recuperacao" "true"
  collect_node_talos_snapshot "${TARGET_IP}" "${OUT_DIR}/03_pos_recuperacao" "" "true" "${TARGET_IS_CP}"

  if [[ "${MODE}" == "ha" && -n "${SURVIVOR_WORKER_IP}" ]]; then
    collect_node_talos_snapshot "${SURVIVOR_WORKER_IP}" "${OUT_DIR}/03_pos_recuperacao" "survivor_worker_" "false" "false"
  fi

  log_ok "Coleta pós-recuperação concluída."
}

# ------------------------------------------------------------------------------
# Fase 4: Geração do relatório consolidado em Markdown (resumo_metricas.md)
# ------------------------------------------------------------------------------
generate_markdown_report() {
  log_step "Gerando relatório consolidado em Markdown (${OUT_DIR}/resumo_metricas.md)"

  local report_file="${OUT_DIR}/resumo_metricas.md"
  local oom_count dmesg_net_lines
  oom_count=$(grep -ciE "out of memory|killed process|oom-killer" "${OUT_DIR}/03_pos_recuperacao/talos_dmesg.log" 2>/dev/null || true)
  oom_count="${oom_count:-0}"
  dmesg_net_lines=$(grep -iE "e1000|enp0s|flannel|cni0|link becomes ready" "${OUT_DIR}/03_pos_recuperacao/talos_dmesg.log" 2>/dev/null | head -n 12 || true)

  local pre_cri_nginx post_cri_nginx pre_stats post_stats target_services
  pre_cri_nginx=$(grep -E "NAMESPACE|nginx" "${OUT_DIR}/01_pre_falha/talos_containers_cri.log" 2>/dev/null || true)
  post_cri_nginx=$(grep -E "NAMESPACE|nginx" "${OUT_DIR}/03_pos_recuperacao/talos_containers_cri.log" 2>/dev/null || true)
  if [[ "${MODE}" == "ha" && -f "${OUT_DIR}/03_pos_recuperacao/survivor_worker_talos_containers_cri.log" ]]; then
    post_cri_nginx+=$'\n'$(grep -E "nginx" "${OUT_DIR}/03_pos_recuperacao/survivor_worker_talos_containers_cri.log" 2>/dev/null || true)
  fi

  pre_stats=$(grep -E "NAMESPACE|nginx|kube-apiserver|etcd|kubelet" "${OUT_DIR}/01_pre_falha/talos_stats_cri.log" 2>/dev/null | head -n 15 || true)
  post_stats=$(grep -E "NAMESPACE|nginx|kube-apiserver|etcd|kubelet" "${OUT_DIR}/03_pos_recuperacao/talos_stats_cri.log" 2>/dev/null | head -n 15 || true)
  if [[ "${MODE}" == "ha" && -f "${OUT_DIR}/03_pos_recuperacao/survivor_worker_talos_stats_cri.log" ]]; then
    post_stats+=$'\n# Worker sobrevivente ('"${SURVIVOR_WORKER_VM}"'):\n'$(grep -E "nginx" "${OUT_DIR}/03_pos_recuperacao/survivor_worker_talos_stats_cri.log" 2>/dev/null || true)
  fi

  target_services=$(awk '/=== talosctl service \(/{flag=1; next} /=== talosctl service kubelet/{flag=0} flag' "${OUT_DIR}/03_pos_recuperacao/talos_service.log" 2>/dev/null || true)

  local pod_test_doc=""
  if [[ "${SKIP_POD_TEST}" != "true" ]]; then
    pod_test_doc=", \`pod_self_healing.log\`"
  fi

  local post_fail_doc
  if [[ "${MODE}" == "single" ]]; then
    post_fail_doc="\`single_node_outage.log\`"
  else
    post_fail_doc="\`k8s_nodes_pods.log\`, \`k8s_events.log\` e logs/métricas dos nós sobreviventes (\`survivor_cp_*\`, \`survivor_worker_*\`)"
  fi

  cat > "${report_file}" <<EOF
# Relatório da Tarefa 1 — Carga de Trabalho Básica (Nginx + Self-Healing)

- **Data da execução:** $(date -Is)
- **Cenário validado:** \`${MODE}\` (\`${CLUSTER_NAME}\`)
- **Deployment / Namespace:** \`${DEPLOYMENT_NAME}\` (${DESIRED_REPLICAS} réplicas) em \`${NAMESPACE}\`
- **VM alvo da falha forçada:** \`${TARGET_VM}\` (\`${TARGET_IP}\`)
- **Nó Kubernetes correspondente:** \`${TARGET_NODE}\` (Control Plane: \`${TARGET_IS_CP}\`)
- **Diretório de evidências:** \`${OUT_DIR}\`

---

## 1. Métricas de Sistemas Distribuídos Cronometradas

| Métrica | Valor Medido | O que comprova na arquitetura |
|---|---:|---|
| **Self-healing de Pod** (\`kubectl delete pod\` → \`${DESIRED_REPLICAS}/${DESIRED_REPLICAS}\` Running) | \`${POD_HEAL_SECONDS}s\` | Reconciliação imediata pelo \`ReplicaSetController\` mantendo o estado desejado. |
| **Detecção de falha do Nó VM** (\`poweroff\` → \`NotReady\`) | \`${NODE_NOTREADY_SECONDS}s\` | Monitoramento de *heartbeat/lease* pelo \`kube-controller-manager\` (\`node-monitor-grace-period\`, ~40s). |
| **Self-healing após \`NotReady\`** (reagendamento em nós saudáveis) | \`${EVICTION_HEAL_SECONDS}s\` (Total: \`${TOTAL_HA_HEAL_SECONDS}s\`, Reagendado: \`${HA_RESCHEDULED_OK}\`) | Governado pela *toleration* \`node.kubernetes.io/unreachable\` (evita migração prematura em falhas breves). |
| **Boot e saúde do Talos + \`kubelet\`** (\`startvm\` → \`Running/OK\`) | \`${TALOS_KUBELET_BOOT_SECONDS}s\` | Leveza e imutabilidade do SO Talos Linux subindo serviços em cadeia (\`network\` → \`cri\` → \`kubelet\`). |
| **Retorno do Nó ao cluster** (\`startvm\` → \`Ready\`) | \`${NODE_READY_SECONDS}s\` | Re-registro do \`kubelet\` junto ao \`kube-apiserver\` e reativação da rede CNI. |
| **Recuperação da aplicação** (\`startvm\` → \`${DESIRED_REPLICAS}/${DESIRED_REPLICAS}\` Running) | \`${CLUSTER_RECOVER_SECONDS}s\` | Disponibilidade plena das ${DESIRED_REPLICAS} réplicas após restauração do cenário. |

---

## 2. Análise de Contêineres e Métricas (\`talosctl containers\` e \`talosctl stats\`)

### Contêineres Nginx (\`--namespace cri\`) — Pré-falha (\`${TARGET_VM}\`)
\`\`\`text
${pre_cri_nginx:-(nenhum contêiner nginx encontrado no nó alvo pré-falha)}
\`\`\`

### Contêineres Nginx (\`--namespace cri\`) — Pós-recuperação
\`\`\`text
${post_cri_nginx:-(os Pods nginx permaneceram nos nós sobreviventes ou ainda em transição)}
\`\`\`

> **Nota de arquitetura:** No cenário **HA**, após o retorno de \`${TARGET_VM}\` ao estado \`Ready\`, o Kubernetes mantém as réplicas já reagendadas nos Workers sobreviventes (não há rebalanceamento automático de Pods saudáveis), enquanto no **Single-Node** as 3 réplicas retornam com novos \`ID\` e \`PID\` no mesmo nó.

### Consumo de CPU e Memória (\`talosctl stats --namespace cri\`) — Pré-falha
\`\`\`text
${pre_stats:-(sem dados)}
\`\`\`

### Consumo de CPU e Memória (\`talosctl stats --namespace cri\`) — Pós-recuperação
\`\`\`text
${post_stats:-(sem dados)}
\`\`\`

---

## 3. Estado dos Serviços do Talos (\`talosctl service\`) Pós-Recuperação

\`\`\`text
${target_services:-(sem dados)}
\`\`\`

---

## 4. Análise do Kernel (\`talosctl dmesg\`) Pós-Recuperação

- **Ocorrências de OOM / Killed process:** \`${oom_count}\`
- **Eventos de rede e CNI observados no \`dmesg\`:**

\`\`\`text
${dmesg_net_lines:-(consulte 03_pos_recuperacao/talos_dmesg.log para saída completa)}
\`\`\`

---

## 5. Arquivos de Evidências Gerados

- \`01_pre_falha/\`: \`k8s_nodes_pods.log\`, \`talos_containers_cri.log\`, \`talos_containers_system.log\`, \`talos_stats_cri.log\`, \`talos_service.log\`, \`talos_memory_processes.log\`${pod_test_doc}
- \`02_pos_falha/\`: ${post_fail_doc}
- \`03_pos_recuperacao/\`: \`k8s_nodes_pods.log\`, \`k8s_events.log\`, \`talos_logs_kubelet.log\`, \`talos_logs_cri.log\`, \`talos_logs_controller_runtime.log\`, \`talos_dmesg.log\`, \`talos_containers_cri.log\`, \`talos_containers_system.log\`, \`talos_stats_cri.log\`, \`talos_service.log\`, \`talos_memory_processes.log\`
EOF

  log_ok "Relatório gerado: ${report_file}"
}

main() {
  parse_args "$@"
  check_prerequisites
  detect_or_validate_scenario
  ensure_cluster_accessible
  validate_workload_ready

  if [[ -z "${OUT_DIR}" ]]; then
    OUT_DIR="${SCRIPT_DIR}/logs/${MODE}-$(date +%Y%m%d-%H%M%S)"
  fi
  mkdir -p "${OUT_DIR}/01_pre_falha" "${OUT_DIR}/02_pos_falha" "${OUT_DIR}/03_pos_recuperacao"

  run_pod_self_healing_test
  select_target_and_survivors
  collect_pre_failure_baseline
  simulate_failure_and_inspect
  restore_vm_and_inspect
  generate_markdown_report

  cat <<EOF

======================================================================
 Execução da Tarefa 1 concluída! (Cenário: ${MODE})
======================================================================
 VM testada e restaurada: ${TARGET_VM} (${TARGET_IP} / ${TARGET_NODE})
 Relatório Markdown:      ${OUT_DIR}/resumo_metricas.md
 Logs detalhados:         ${OUT_DIR}/
======================================================================
EOF
}

main "$@"
