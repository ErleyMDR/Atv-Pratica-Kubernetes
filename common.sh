#!/usr/bin/env bash
# ==============================================================================
# Biblioteca compartilhada entre setup.sh e start.sh (Tarefa 0 — Talos + VBox)
# ==============================================================================

# ------------------------------------------------------------------------------
# Configurações padrão (podem ser sobrescritas via variáveis de ambiente ou flags)
# ------------------------------------------------------------------------------
VBOX_DIR="${VBOX_DIR:-${HOME}/talos-vbox}"
CLUSTER_DIR="${CLUSTER_DIR:-}"
CLUSTER_NAME="${CLUSTER_NAME:-}"

MODE="${MODE:-single}"             # single | ha
MODE_EXPLICIT="${MODE_EXPLICIT:-false}"
VM_START_TYPE="${VM_START_TYPE:-headless}" # headless | gui
ISO_PATH="${TALOS_ISO:-${VBOX_DIR}/metal-amd64.iso}"
ISO_EXPLICIT="${TALOS_ISO:+true}"
TALOS_VERSION="${TALOS_VERSION:-}" # Detectada automaticamente via talosctl se vazia

# Rede Host-only (VirtualBox)
HOSTONLY_IF="${HOSTONLY_IF:-vboxnet0}"
HOSTONLY_IP="${HOSTONLY_IP:-192.168.56.1}"
HOSTONLY_NETMASK="${HOSTONLY_NETMASK:-255.255.255.0}"
HOSTONLY_SUBNET="${HOSTONLY_SUBNET:-192.168.56.0/24}"
DHCP_SERVER_IP="${DHCP_SERVER_IP:-192.168.56.100}"
DHCP_LOWER_IP="${DHCP_LOWER_IP:-192.168.56.101}"
DHCP_UPPER_IP="${DHCP_UPPER_IP:-192.168.56.254}"
NIC_TYPE="${NIC_TYPE:-82540EM}"    # 82540EM evita stalls de TCP no NAT do VirtualBox com virtio

# Recursos das VMs (Single-Node conforme Tarefa 0 §3.4; HA conforme create_vms.sh)
SINGLE_VM_NAME="talos-controlplane"
SINGLE_VM_IP="192.168.56.101"
SINGLE_RAM="${SINGLE_RAM:-4096}"
SINGLE_CPUS="${SINGLE_CPUS:-2}"
SINGLE_DISK="${SINGLE_DISK:-30000}"

HA_CP_RAM="${HA_CP_RAM:-1900}"
HA_CP_CPUS="${HA_CP_CPUS:-2}"
HA_CP_DISK="${HA_CP_DISK:-20000}"

HA_WORKER_RAM="${HA_WORKER_RAM:-1024}"
HA_WORKER_CPUS="${HA_WORKER_CPUS:-1}"
HA_WORKER_DISK="${HA_WORKER_DISK:-40000}"

# Opções comuns
CUSTOM_ENDPOINT_IP=""
REMOVE_TAINT="auto"                # auto (true em single, false em ha) | true | false
REMOVE_TAINT_EXPLICIT=""
FORCE_REGEN="false"
WAIT_TIMEOUT_BOOT="${WAIT_TIMEOUT_BOOT:-180}"
WAIT_TIMEOUT_INSTALL="${WAIT_TIMEOUT_INSTALL:-900}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-15m}"

# Arrays populados em init_topology()
CP_NAMES=()
CP_IPS=()
WORKER_NAMES=()
WORKER_IPS=()
ALL_VMS=()
OTHER_MODE_VMS=()
REQUIRED_CONFIG_FILES=()

# Arrays populados pelas validações
MISSING_VMS=()
EXISTING_VMS=()
MISSING_CONFIGS=()
EXISTING_CONFIGS=()

# ------------------------------------------------------------------------------
# Utilitários de log
# ------------------------------------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_step()  { echo -e "\n${BLUE}==>${NC} ${1}"; }
log_info()  { echo -e "    [INFO] ${1}"; }
log_ok()    { echo -e "    ${GREEN}[OK]${NC} ${1}"; }
log_warn()  { echo -e "    ${YELLOW}[WARN]${NC} ${1}"; }
log_error() { echo -e "    ${RED}[ERRO]${NC} ${1}" >&2; }

# ------------------------------------------------------------------------------
# Topologia dos cenários (Single-Node e High Availability)
# ------------------------------------------------------------------------------
init_topology() {
  if [[ "${MODE}" != "single" && "${MODE}" != "ha" ]]; then
    log_error "Modo inválido '${MODE}'. Use 'single' ou 'ha'."
    exit 1
  fi

  if [[ "${REMOVE_TAINT}" == "auto" ]]; then
    if [[ "${MODE}" == "single" ]]; then
      REMOVE_TAINT="true"
    else
      REMOVE_TAINT="false"
    fi
  fi

  if [[ "${MODE}" == "single" ]]; then
    CP_NAMES=("${SINGLE_VM_NAME}")
    CP_IPS=("${SINGLE_VM_IP}")
    WORKER_NAMES=()
    WORKER_IPS=()
    OTHER_MODE_VMS=("talos-cp-1" "talos-cp-2" "talos-cp-3" "talos-worker-1" "talos-worker-2" "talos-worker-3")
    CLUSTER_DIR="${CLUSTER_DIR:-${HOME}/talos-cluster}"
    CLUSTER_NAME="${CLUSTER_NAME:-talos-cluster}"
  else
    CP_NAMES=("talos-cp-1" "talos-cp-2" "talos-cp-3")
    CP_IPS=("192.168.56.201" "192.168.56.202" "192.168.56.203")
    WORKER_NAMES=("talos-worker-1" "talos-worker-2" "talos-worker-3")
    WORKER_IPS=("192.168.56.211" "192.168.56.212" "192.168.56.213")
    OTHER_MODE_VMS=("${SINGLE_VM_NAME}")
    CLUSTER_DIR="${CLUSTER_DIR:-${HOME}/talos-cluster-ha}"
    CLUSTER_NAME="${CLUSTER_NAME:-talos-cluster-ha}"
  fi

  ALL_VMS=("${CP_NAMES[@]}" "${WORKER_NAMES[@]}")
  BOOTSTRAP_IP="${CP_IPS[0]}"
  CLUSTER_ENDPOINT_IP="${CUSTOM_ENDPOINT_IP:-${BOOTSTRAP_IP}}"
  TALOSCONFIG_PATH="${CLUSTER_DIR}/talosconfig"
  KUBECONFIG_PATH="${CLUSTER_DIR}/kubeconfig"

  REQUIRED_CONFIG_FILES=(
    "${CLUSTER_DIR}/controlplane.yaml"
    "${CLUSTER_DIR}/worker.yaml"
    "${TALOSCONFIG_PATH}"
    "${KUBECONFIG_PATH}"
  )
}

# ------------------------------------------------------------------------------
# Pré-requisitos no host (Tarefa 0 §3.1–3.3)
# ------------------------------------------------------------------------------
check_prerequisites() {
  local extra_cmds=("$@")
  local required_cmds=(VBoxManage talosctl kubectl nc "${extra_cmds[@]}")

  log_step "Verificando ferramentas necessárias (${required_cmds[*]})"

  local missing=()
  local cmd
  for cmd in "${required_cmds[@]}"; do
    if ! command -v "${cmd}" >/dev/null 2>&1; then
      missing+=("${cmd}")
    fi
  done

  if [[ ${#missing[@]} -gt 0 ]]; then
    log_error "Ferramentas ausentes no host: ${missing[*]}"
    log_info "Instale os pacotes necessários antes de continuar (Tarefa 0 §3.1–3.3)."
    exit 1
  fi

  local vbox_ver talos_ver k8s_ver
  vbox_ver=$(VBoxManage --version)
  talos_ver=$(talosctl version --client --short | awk '/Talos/ {print $2}' || true)
  k8s_ver=$(kubectl version --client 2>/dev/null | head -n 1 || true)

  log_ok "VirtualBox: ${vbox_ver}"
  log_ok "talosctl:   ${talos_ver:-instalado}"
  log_ok "kubectl:    ${k8s_ver:-instalado}"

  if [[ -z "${TALOS_VERSION}" && -n "${talos_ver}" ]]; then
    TALOS_VERSION="${talos_ver}"
  fi
}

# ------------------------------------------------------------------------------
# Helpers de VirtualBox e validações de existência
# ------------------------------------------------------------------------------
vm_exists() {
  local name="$1"
  VBoxManage list vms | grep -Fq "\"${name}\""
}

vm_is_running() {
  local name="$1"
  VBoxManage list runningvms | grep -Fq "\"${name}\""
}

get_vm_state() {
  local name="$1"
  VBoxManage showvminfo "${name}" --machinereadable 2>/dev/null \
    | sed -n 's/^VMState="\([^"]*\)"/\1/p'
}

list_vm_attached_isos() {
  local name="$1"
  VBoxManage showvminfo "${name}" --machinereadable 2>/dev/null | awk '
    { sub(/\r$/, "") }
    /^storagecontrollername[0-9]+="/ {
      val = $0
      sub(/^storagecontrollername[0-9]+="/, "", val)
      sub(/"$/, "", val)
      ctrls[val] = 1
      next
    }
    /^".*-[0-9]+-[0-9]+"=".*\.[iI][sS][oO]"$/ {
      iso_lines[++n] = $0
    }
    END {
      for (i = 1; i <= n; i++) {
        line = iso_lines[i]
        sub(/^"/, "", line)
        idx = index(line, "\"=\"")
        if (idx == 0) continue
        key = substr(line, 1, idx - 1)
        med = substr(line, idx + 3)
        sub(/"$/, "", med)
        for (c in ctrls) {
          prefix = c "-"
          if (index(key, prefix) == 1) {
            rest = substr(key, length(prefix) + 1)
            if (rest ~ /^[0-9]+-[0-9]+$/) {
              split(rest, pd, "-")
              print c "|" pd[1] "|" pd[2] "|" med
            }
          }
        }
      }
    }
  '
}

# Ejeta qualquer ISO anexada à VM para evitar que o firmware UEFI dê boot pela ISO
# (o que dispara talos.halt_if_installed em nós já instalados no disco).
# Retorna 0 se ejetou pelo menos uma ISO; retorna 1 caso contrário.
eject_vm_iso() {
  local name="$1"
  local state
  state="$(get_vm_state "${name}")"

  local iso_entries=()
  local entry
  while IFS= read -r entry; do
    [[ -n "${entry}" ]] && iso_entries+=("${entry}")
  done < <(list_vm_attached_isos "${name}")

  if [[ ${#iso_entries[@]} -eq 0 ]]; then
    return 1
  fi

  if [[ "${state}" == "saved" ]]; then
    log_warn "VM '${name}' está em estado 'saved' com ISO anexada; será ejetada após retomar."
    return 1
  fi

  local ejected=0
  local ctrl port dev med
  for entry in "${iso_entries[@]}"; do
    IFS='|' read -r ctrl port dev med <<< "${entry}"
    local attach_args=(
      storageattach "${name}"
      --storagectl "${ctrl}"
      --port "${port}"
      --device "${dev}"
      --type dvddrive
      --medium emptydrive
    )
    if [[ "${state}" == "running" ]]; then
      attach_args+=(--forceunmount)
    fi

    if VBoxManage "${attach_args[@]}" >/dev/null 2>&1; then
      log_ok "ISO ejetada de '${name}' (${ctrl} ${port}:${dev} — $(basename "${med}"))."
      ejected=1
    else
      log_warn "Não foi possível ejetar ISO de '${name}' (${ctrl} ${port}:${dev})."
    fi
  done

  [[ ${ejected} -eq 1 ]]
}

eject_scenario_isos() {
  local reset_if_unresponsive="${1:-false}"
  local any_iso="false"
  local i name ip state
  local all_ips=("${CP_IPS[@]}" "${WORKER_IPS[@]}")

  for i in "${!ALL_VMS[@]}"; do
    name="${ALL_VMS[$i]}"
    ip="${all_ips[$i]}"
    if ! vm_exists "${name}"; then
      continue
    fi

    state="$(get_vm_state "${name}")"
    if eject_vm_iso "${name}"; then
      any_iso="true"
      if [[ "${reset_if_unresponsive}" == "true" && "${state}" == "running" ]]; then
        if ! talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${ip}" --nodes "${ip}" version >/dev/null 2>&1; then
          log_warn "VM '${name}' estava em execução com a ISO anexada e sem resposta na API Talos (possível haltIfInstalled). Reiniciando pelo disco..."
          VBoxManage controlvm "${name}" reset >/dev/null 2>&1 || true
        fi
      fi
    fi
  done

  if [[ "${any_iso}" == "true" ]]; then
    log_info "ISOs removidas para garantir boot pelo disco instalado."
  fi
}

get_vbox_default_machine_folder() {
  VBoxManage list systemproperties | sed -n 's/^Default machine folder:[[:space:]]*//p'
}

check_scenario_vms() {
  MISSING_VMS=()
  EXISTING_VMS=()

  local name
  for name in "${ALL_VMS[@]}"; do
    if vm_exists "${name}"; then
      EXISTING_VMS+=("${name}")
    else
      MISSING_VMS+=("${name}")
    fi
  done

  [[ ${#MISSING_VMS[@]} -eq 0 ]]
}

check_scenario_configs() {
  MISSING_CONFIGS=()
  EXISTING_CONFIGS=()

  local file
  for file in "${REQUIRED_CONFIG_FILES[@]}"; do
    if [[ -s "${file}" ]]; then
      EXISTING_CONFIGS+=("${file}")
    else
      MISSING_CONFIGS+=("${file}")
    fi
  done

  [[ ${#MISSING_CONFIGS[@]} -eq 0 ]]
}

check_conflicting_running_vms() {
  # Single-Node (192.168.56.101) e HA (192.168.56.201-203 / 211-213) usam faixas
  # distintas de IP. Apenas alerta sobre uso de RAM/CPU se o outro cenário estiver ativo.
  local other_running=()
  local name
  for name in "${OTHER_MODE_VMS[@]}"; do
    if vm_is_running "${name}"; then
      other_running+=("${name}")
    fi
  done

  if [[ ${#other_running[@]} -gt 0 ]]; then
    log_warn "VMs do outro cenário também estão em execução: ${other_running[*]}"
    log_info "Se desejar liberar RAM/CPU, pare o outro cenário com --stop."
  fi
  return 0
}

prune_stale_dhcp_configs() {
  local removed=0
  local uuid slot
  while read -r uuid slot; do
    [[ -z "${uuid}" || -z "${slot}" ]] && continue
    VBoxManage dhcpserver modify --interface="${HOSTONLY_IF}" \
      --vm="${uuid}" \
      --nic="$((slot + 1))" \
      --remove-config >/dev/null 2>&1 || true
    removed=$((removed + 1))
  done < <(
    VBoxManage list dhcpservers 2>/dev/null | awk -v net="HostInterfaceNetworking-${HOSTONLY_IF}" '
      /^NetworkName:/ { in_net = ($2 == net) }
      in_net && /Individual Config:.*VM NIC:/ && /VBOX_E_OBJECT_NOT_FOUND/ {
        for (i = 1; i <= NF; i++) {
          if ($i == "NIC:") uuid = $(i+1)
          if ($i == "slot") {
            slot = $(i+1)
            gsub(/,/, "", slot)
          }
        }
        if (uuid != "" && slot != "") {
          print uuid, slot
          uuid = ""; slot = ""
        }
      }
    '
  )

  if (( removed > 0 )); then
    log_warn "Removidas ${removed} reserva(s) DHCP órfã(s) de ${HOSTONLY_IF}."
  fi
}

ensure_dhcp_server_running() {
  prune_stale_dhcp_configs
  if ! VBoxManage dhcpserver restart --interface="${HOSTONLY_IF}" >/dev/null 2>&1; then
    if ! VBoxManage dhcpserver start --interface="${HOSTONLY_IF}" >/dev/null 2>&1; then
      log_warn "Não foi possível iniciar o servidor DHCP de ${HOSTONLY_IF} explicitamente."
    fi
  fi
}

# ------------------------------------------------------------------------------
# Rede Host-only e controle de inicialização/parada das VMs
# ------------------------------------------------------------------------------
setup_hostonly_network() {
  log_step "Configurando rede Host-only (${HOSTONLY_IF}) e servidor DHCP"

  if ! VBoxManage list hostonlyifs | awk '/^Name:/ {print $2}' | grep -qx "${HOSTONLY_IF}"; then
    log_info "Criando interface Host-only..."
    local created_if
    created_if=$(VBoxManage hostonlyif create | sed -n "s/.*'\([^']*\)'.*/\1/p")
    HOSTONLY_IF="${created_if:-${HOSTONLY_IF}}"
    log_ok "Interface criada: ${HOSTONLY_IF}"
  else
    log_info "Interface ${HOSTONLY_IF} já existe."
  fi

  VBoxManage hostonlyif ipconfig "${HOSTONLY_IF}" \
    --ip "${HOSTONLY_IP}" \
    --netmask "${HOSTONLY_NETMASK}"

  if VBoxManage list dhcpservers | grep -q "HostInterfaceNetworking-${HOSTONLY_IF}"; then
    log_info "Atualizando servidor DHCP existente em ${HOSTONLY_IF}..."
    VBoxManage dhcpserver modify --interface="${HOSTONLY_IF}" \
      --server-ip="${DHCP_SERVER_IP}" \
      --netmask="${HOSTONLY_NETMASK}" \
      --lower-ip="${DHCP_LOWER_IP}" \
      --upper-ip="${DHCP_UPPER_IP}" \
      --enable
  else
    log_info "Criando servidor DHCP em ${HOSTONLY_IF}..."
    VBoxManage dhcpserver add --interface="${HOSTONLY_IF}" \
      --server-ip="${DHCP_SERVER_IP}" \
      --netmask="${HOSTONLY_NETMASK}" \
      --lower-ip="${DHCP_LOWER_IP}" \
      --upper-ip="${DHCP_UPPER_IP}" \
      --enable
  fi

  prune_stale_dhcp_configs
  log_ok "Rede ${HOSTONLY_IF} (${HOSTONLY_IP}/24) e DHCP (${DHCP_LOWER_IP}-${DHCP_UPPER_IP}) prontos."
}

start_scenario_vms() {
  log_step "Iniciando máquinas virtuais do cenário '${MODE}' (${VM_START_TYPE})"

  ensure_dhcp_server_running

  local name
  for name in "${ALL_VMS[@]}"; do
    if vm_is_running "${name}"; then
      log_info "VM '${name}' já está em execução."
    else
      log_info "Iniciando VM '${name}' (${VM_START_TYPE})..."
      VBoxManage startvm "${name}" --type "${VM_START_TYPE}" >/dev/null
      log_ok "VM '${name}' iniciada."
    fi
  done
}

stop_scenario_vms() {
  log_step "Parando máquinas virtuais do cenário '${MODE}'"

  local name
  for name in "${ALL_VMS[@]}"; do
    if ! vm_exists "${name}"; then
      log_info "VM '${name}' não existe."
      continue
    fi

    if ! vm_is_running "${name}"; then
      log_info "VM '${name}' já está desligada."
      continue
    fi

    log_info "Enviando sinal ACPI de desligamento para '${name}'..."
    VBoxManage controlvm "${name}" acpipowerbutton >/dev/null 2>&1 || true

    local waited=0
    while vm_is_running "${name}" && (( waited < 20 )); do
      sleep 2
      waited=$((waited + 2))
    done

    if vm_is_running "${name}"; then
      log_warn "VM '${name}' não desligou via ACPI após 20s. Forçando poweroff..."
      VBoxManage controlvm "${name}" poweroff >/dev/null 2>&1 || true
    fi

    log_ok "VM '${name}' desligada."
  done
}

# ------------------------------------------------------------------------------
# Espera por portas, API Talos, saúde e validação do cluster
# ------------------------------------------------------------------------------
wait_for_port() {
  local ip="$1"
  local port="$2"
  local label="$3"
  local timeout="$4"
  local start_ts now elapsed last_log=0
  start_ts=$(date +%s)

  log_info "Aguardando ${label} em ${ip}:${port} (timeout: ${timeout}s)..."
  while ! nc -z -w 2 "${ip}" "${port}" >/dev/null 2>&1; do
    now=$(date +%s)
    elapsed=$((now - start_ts))
    if (( elapsed >= timeout )); then
      log_error "Timeout aguardando ${ip}:${port} (${label})."
      return 1
    fi
    if (( elapsed - last_log >= 15 )); then
      log_info "Ainda aguardando ${ip}:${port}... (${elapsed}s/${timeout}s)"
      last_log=${elapsed}
    fi
    sleep 3
  done
  log_ok "${label} acessível em ${ip}:${port}."
}

wait_for_talos_authenticated() {
  local ip="$1"
  local timeout="$2"
  local initial_delay="${3:-0}"
  local start_ts now elapsed last_log=0
  start_ts=$(date +%s)

  log_info "Aguardando API autenticada do Talos em ${ip}:50000 (timeout: ${timeout}s)..."
  if (( initial_delay > 0 )); then
    sleep "${initial_delay}"
  fi

  while ! talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${ip}" --nodes "${ip}" version >/dev/null 2>&1; do
    now=$(date +%s)
    elapsed=$((now - start_ts))
    if (( elapsed >= timeout )); then
      log_error "Timeout aguardando API autenticada do Talos em ${ip}:50000."
      print_diagnostics
      return 1
    fi
    if (( elapsed - last_log >= 20 )); then
      log_info "Ainda aguardando API autenticada em ${ip}:50000... (${elapsed}s/${timeout}s)"
      last_log=${elapsed}
    fi
    sleep 5
  done
  log_ok "API autenticada do Talos ativa em ${ip}:50000."
}

verify_cluster_health() {
  log_step "Verificando saúde do cluster (talosctl health)"
  local cp_csv worker_csv
  cp_csv=$(IFS=,; echo "${CP_IPS[*]}")

  local health_cmd=(
    talosctl
    --talosconfig "${TALOSCONFIG_PATH}"
    --endpoints "${BOOTSTRAP_IP}"
    --nodes "${BOOTSTRAP_IP}"
    health
    --control-plane-nodes "${cp_csv}"
    --wait-timeout "${HEALTH_TIMEOUT}"
  )

  if [[ ${#WORKER_IPS[@]} -gt 0 ]]; then
    worker_csv=$(IFS=,; echo "${WORKER_IPS[*]}")
    health_cmd+=(--worker-nodes "${worker_csv}")
  fi

  if ! "${health_cmd[@]}"; then
    log_error "Verificação de saúde (talosctl health) reportou erro."
    print_diagnostics
    exit 1
  fi

  log_ok "Cluster saudável segundo talosctl health."
}

ensure_kubeconfig_endpoint() {
  export KUBECONFIG="${KUBECONFIG_PATH}"
  log_ok "KUBECONFIG=${KUBECONFIG}"

  local expected_server="https://${CLUSTER_ENDPOINT_IP}:6443"
  local current_server
  current_server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
  log_info "Endpoint registrado no kubeconfig: ${current_server}"

  if [[ "${current_server}" != "${expected_server}" ]]; then
    log_warn "Endpoint divergente (esperado: ${expected_server}). Corrigindo conforme §7.5..."
    local k8s_cluster_name
    k8s_cluster_name=$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')
    kubectl config set-cluster "${k8s_cluster_name}" --server="${expected_server}"
    log_ok "Endpoint do cluster '${k8s_cluster_name}' atualizado para ${expected_server}."
  else
    log_ok "Endpoint do kubeconfig validado (${expected_server})."
  fi
}

validate_cluster() {
  log_step "Validando nós, Pods e Services do cluster Kubernetes"

  export KUBECONFIG="${KUBECONFIG_PATH}"
  local expected_count=${#ALL_VMS[@]}
  local elapsed=0
  local timeout=180

  log_info "Aguardando ${expected_count} nó(s) em estado Ready..."
  while true; do
    local ready_count
    ready_count=$(kubectl get nodes --no-headers 2>/dev/null | awk '$2 == "Ready" {count++} END {print count+0}' || echo 0)
    if (( ready_count >= expected_count )); then
      break
    fi
    if (( elapsed >= timeout )); then
      log_warn "Apenas ${ready_count}/${expected_count} nós Ready após ${timeout}s."
      break
    fi
    sleep 5
    elapsed=$((elapsed + 5))
  done

  echo ""
  log_info "kubectl get nodes -o wide"
  kubectl get nodes -o wide

  echo ""
  log_info "kubectl get pods -A"
  kubectl get pods -A

  echo ""
  log_info "kubectl get services -A"
  kubectl get services -A
}

configure_control_plane_taint() {
  export KUBECONFIG="${KUBECONFIG_PATH}"

  if [[ "${REMOVE_TAINT}" != "true" ]]; then
    log_step "Mantendo taint do Control Plane (use --remove-taint para remover)"
    return 0
  fi

  log_step "Removendo taint do Control Plane (permitir agendamento de Pods)"

  if kubectl get nodes -o jsonpath='{.items[*].spec.taints[*].key}' 2>/dev/null | grep -q "node-role.kubernetes.io/control-plane"; then
    kubectl taint nodes --all node-role.kubernetes.io/control-plane-
    log_ok "Taint node-role.kubernetes.io/control-plane removido."
  else
    log_info "Taint node-role.kubernetes.io/control-plane já não estava aplicado."
  fi

  log_info "Verificação dos Taints nos nós:"
  kubectl describe nodes | grep -E "^Name:|Taints:" || true
}

print_diagnostics() {
  cat <<EOF

----------------------------------------------------------------------
Comandos de diagnóstico (Tarefa 0 §10):
  export TALOSCONFIG="${TALOSCONFIG_PATH}"
  export KUBECONFIG="${KUBECONFIG_PATH}"

  nc -vz ${BOOTSTRAP_IP} 50000
  nc -vz ${CLUSTER_ENDPOINT_IP} 6443
  talosctl health --nodes ${BOOTSTRAP_IP}
  talosctl service --nodes ${BOOTSTRAP_IP}
  talosctl logs kubelet --nodes ${BOOTSTRAP_IP}
  kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}{"\n"}'
----------------------------------------------------------------------
EOF
}

print_summary() {
  local title="${1:-Cluster pronto!}"
  cat <<EOF

======================================================================
 ${title} (Modo: ${MODE})
======================================================================
 Cluster:      ${CLUSTER_NAME}
 Endpoint API: https://${CLUSTER_ENDPOINT_IP}:6443
 ControlPlane: ${CP_IPS[*]}
 Workers:      ${WORKER_IPS[*]:-(nenhum — Single-Node)}
 TALOSCONFIG:  ${TALOSCONFIG_PATH}
 KUBECONFIG:   ${KUBECONFIG_PATH}

 Para usar talosctl e kubectl no seu terminal atual, execute:
   export TALOSCONFIG="${TALOSCONFIG_PATH}"
   export KUBECONFIG="${KUBECONFIG_PATH}"

  (Opcional) Adicione as duas linhas acima ao ~/.bashrc para persistir.
======================================================================
EOF
}

# ------------------------------------------------------------------------------
# Helpers compartilhados entre tarefas (detecção de cenário e mapeamento de nós)
# ------------------------------------------------------------------------------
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

get_k8s_node_by_ip() {
  local target_ip="$1"
  kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.addresses[?(@.type=="InternalIP")].address}{"\n"}{end}' 2>/dev/null \
    | awk -v ip="${target_ip}" '$2 == ip {print $1; exit}'
}

get_ip_by_k8s_node() {
  local node_name="$1"
  kubectl get node "${node_name}" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}' 2>/dev/null || true
}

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

get_node_k8s_version() {
  local node_name="$1"
  kubectl get node "${node_name}" -o jsonpath='{.status.nodeInfo.kubeletVersion}' 2>/dev/null || true
}

get_node_talos_version() {
  local node_ip="$1"
  talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" version --short 2>/dev/null \
    | awk '/^Server:/{s=1; next} s && $1 == "Tag:" {print $2; exit}'
}

get_local_pv_nodes() {
  kubectl get pv -o jsonpath='{range .items[*]}{.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0]}{"\n"}{end}' 2>/dev/null \
    | sed '/^$/d' | sort -u || true
}

get_default_talos_installer_image() {
  local target_ver="$1"
  local repo_base=""
  if [[ -f "${CLUSTER_DIR}/controlplane.yaml" ]]; then
    repo_base=$(grep -oE 'factory\.talos\.dev/metal-installer/[a-f0-9]+' "${CLUSTER_DIR}/controlplane.yaml" 2>/dev/null | head -n 1 || true)
  fi
  repo_base="${repo_base:-factory.talos.dev/metal-installer/376567988ad370138ad8b2698212367b8edcb69b5fd68c80be1f2ec7d603b4ba}"
  echo "${repo_base}:${target_ver}"
}

# Monta a fila ordenada segura para drain + talosctl upgrade:
#   1) Workers sem PV local  2) Workers com PV local  3) CPs secundários  4) CP bootstrap
ORDERED_UPGRADE_VMS=()
ORDERED_UPGRADE_IPS=()

build_ordered_upgrade_queue() {
  ORDERED_UPGRADE_VMS=()
  ORDERED_UPGRADE_IPS=()

  local pv_nodes
  pv_nodes=$(get_local_pv_nodes)

  local i k8s_node
  local workers_no_pv_vm=() workers_no_pv_ip=()
  local workers_pv_vm=() workers_pv_ip=()

  for i in "${!WORKER_NAMES[@]}"; do
    k8s_node=$(get_k8s_node_by_ip "${WORKER_IPS[$i]}")
    if [[ -n "${k8s_node}" ]] && echo "${pv_nodes}" | grep -qx "${k8s_node}"; then
      workers_pv_vm+=("${WORKER_NAMES[$i]}")
      workers_pv_ip+=("${WORKER_IPS[$i]}")
    else
      workers_no_pv_vm+=("${WORKER_NAMES[$i]}")
      workers_no_pv_ip+=("${WORKER_IPS[$i]}")
    fi
  done

  for i in "${!workers_no_pv_vm[@]}"; do
    ORDERED_UPGRADE_VMS+=("${workers_no_pv_vm[$i]}")
    ORDERED_UPGRADE_IPS+=("${workers_no_pv_ip[$i]}")
  done

  for i in "${!workers_pv_vm[@]}"; do
    ORDERED_UPGRADE_VMS+=("${workers_pv_vm[$i]}")
    ORDERED_UPGRADE_IPS+=("${workers_pv_ip[$i]}")
  done

  for i in "${!CP_NAMES[@]}"; do
    if (( i > 0 )); then
      ORDERED_UPGRADE_VMS+=("${CP_NAMES[$i]}")
      ORDERED_UPGRADE_IPS+=("${CP_IPS[$i]}")
    fi
  done

  if [[ ${#CP_NAMES[@]} -gt 0 ]]; then
    ORDERED_UPGRADE_VMS+=("${CP_NAMES[0]}")
    ORDERED_UPGRADE_IPS+=("${CP_IPS[0]}")
  fi
}
