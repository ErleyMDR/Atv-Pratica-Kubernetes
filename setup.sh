#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# setup.sh — Criação e provisionamento inicial dos cenários da Tarefa 0
# Baseado em create_vms.sh (VirtualBox + Talos Linux + talosctl + kubectl)
#
# Responsabilidade:
#   Criar rede Host-only/DHCP, baixar ISO do Talos, criar VMs, gerar e aplicar
#   configurações, executar bootstrap, gerar kubeconfig e remover taint.
#
# Para apenas iniciar um cenário já criado (ou validar e chamar setup.sh
# automaticamente quando necessário), utilize: ./start.sh
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

SKIP_VM_CREATE="false"
DESTROY_MODE="false"
STOP_AFTER_SETUP="false"

usage() {
  cat <<EOF
Uso: $(basename "$0") [opções]

Cria e provisiona um cenário Kubernetes com Talos Linux no VirtualBox (Tarefa 0).

Opções:
  -m, --mode <single|ha>    Cenário do cluster (padrão: single)
                              single: 1 VM (talos-controlplane, 4GB RAM, 2 vCPUs, 30GB)
                              ha:     3 Control Planes + 3 Workers (layout create_vms.sh)
      --iso <caminho>       Caminho para a ISO do Talos Linux
                            (padrão: \${VBOX_DIR}/metal-amd64.iso; baixa se ausente)
      --talos-version <ver> Versão do Talos para download da ISO (ex: v1.14.5)
      --endpoint <ip>       IP do endpoint da API Kubernetes (padrão: 192.168.56.101 em single, 192.168.56.201 em ha)
      --cluster-name <nome> Nome do cluster (padrão: talos-cluster / talos-cluster-ha)
      --cluster-dir <dir>   Diretório para configs (padrão: ~/talos-cluster / ~/talos-cluster-ha)
      --gui                 Inicia as VMs com interface gráfica durante o setup
      --headless            Inicia as VMs em modo headless (padrão)
      --remove-taint        Remove taint do Control Plane (ativo por padrão em single)
      --keep-taint          Mantém o taint do Control Plane
      --skip-vm-create      Pula criação de VMs e rede (usa VMs já existentes)
      --force               Regera arquivos em --cluster-dir mesmo se já existirem
      --stop-after          Desliga as VMs ao final do setup (para iniciar depois com start.sh)
      --destroy             Remove as VMs do cenário selecionado e suas reservas DHCP
  -h, --help                Exibe esta ajuda

Exemplos:
  ./$(basename "$0")                                    # Cria cenário Single-Node
  ./$(basename "$0") --mode ha                          # Cria cenário HA (3 CP + 3 Worker)
  ./$(basename "$0") --mode single --stop-after         # Cria e desliga a VM ao final
  ./$(basename "$0") --mode single --destroy            # Remove a VM Single-Node
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -m|--mode)
        MODE="${2:?Faltou valor para --mode (single|ha)}"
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
      --endpoint)
        CUSTOM_ENDPOINT_IP="${2:?Faltou IP para --endpoint}"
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
      --skip-vm-create)
        SKIP_VM_CREATE="true"
        shift
        ;;
      --force)
        FORCE_REGEN="true"
        shift
        ;;
      --stop-after)
        STOP_AFTER_SETUP="true"
        shift
        ;;
      --destroy)
        DESTROY_MODE="true"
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
# Seção 3.6 — Obtenção/verificação da ISO do Talos Linux (AMD64)
# ------------------------------------------------------------------------------
ensure_talos_iso() {
  log_step "Verificando ISO do Talos Linux"
  mkdir -p "${VBOX_DIR}"

  if [[ -f "${ISO_PATH}" ]]; then
    log_ok "ISO encontrada em: ${ISO_PATH}"
    return 0
  fi

  local version="${TALOS_VERSION:-v1.14.5}"
  local iso_url="https://github.com/siderolabs/talos/releases/download/${version}/metal-amd64.iso"

  log_warn "ISO não encontrada em ${ISO_PATH}."
  log_info "Baixando Talos Linux ${version} (metal-amd64.iso)..."
  mkdir -p "$(dirname "${ISO_PATH}")"

  if ! curl -fSL --progress-bar -o "${ISO_PATH}.part" "${iso_url}"; then
    rm -f "${ISO_PATH}.part"
    log_error "Falha ao baixar ISO de ${iso_url}."
    log_info "Você pode baixar manualmente e informar com: --iso /caminho/para/metal-amd64.iso"
    exit 1
  fi

  mv "${ISO_PATH}.part" "${ISO_PATH}"
  log_ok "ISO baixada com sucesso em: ${ISO_PATH}"
}

# ------------------------------------------------------------------------------
# Seção 3.4 — Função base create_talos_vm (evoluída a partir de create_vms.sh)
# ------------------------------------------------------------------------------
cleanup_orphaned_vm_files() {
  local name="$1"
  local vbox_machines_dir
  vbox_machines_dir="$(get_vbox_default_machine_folder)"
  local cleaned="false"

  local vdi_path="${VBOX_DIR}/${name}/${name}.vdi"
  if [[ -f "${vdi_path}" ]]; then
    VBoxManage closemedium disk "${vdi_path}" --delete >/dev/null 2>&1 || true
    cleaned="true"
  fi

  if [[ -d "${VBOX_DIR}/${name}" ]]; then
    rm -rf "${VBOX_DIR:?}/${name}"
    cleaned="true"
  fi

  if [[ -n "${vbox_machines_dir}" && -d "${vbox_machines_dir}/${name}" ]]; then
    rm -rf "${vbox_machines_dir:?}/${name}"
    cleaned="true"
  fi

  [[ "${cleaned}" == "true" ]]
}

create_talos_vm() {
  local NAME=$1
  local MEMORY=$2
  local CPUS=$3
  local DISK_SIZE=$4
  local FIXED_IP=$5

  if vm_exists "${NAME}"; then
    log_warn "VM '${NAME}' já existe. Pulando criação (garantindo reserva DHCP ${FIXED_IP})."
    VBoxManage dhcpserver modify --interface="${HOSTONLY_IF}" \
      --vm="${NAME}" \
      --nic=2 \
      --fixed-address="${FIXED_IP}" || log_warn "Não foi possível atualizar reserva DHCP para '${NAME}'."
    return 0
  fi

  # Remove diretórios/discos residuais de VMs anteriormente desregistradas sem deletar arquivos
  if cleanup_orphaned_vm_files "${NAME}"; then
    log_warn "Resíduos de VM não registrada encontrados para '${NAME}' e removidos antes da criação."
  fi

  mkdir -p "${VBOX_DIR}/${NAME}"

  # Create the VM
  VBoxManage createvm --name "${NAME}" --ostype "Linux_64" --register

  # Configure system settings
  # Em VirtualBox com EFI, o firmware pode continuar dando boot pela ISO mesmo com --boot1 disk;
  # por isso a ISO é ejetada automaticamente logo após o Talos concluir a instalação no disco.
  VBoxManage modifyvm "${NAME}" \
    --memory "${MEMORY}" \
    --cpus "${CPUS}" \
    --boot1 disk \
    --boot2 dvd \
    --boot3 none \
    --boot4 none \
    --firmware efi \
    --rtcuseutc on \
    --graphicscontroller vmsvga \
    --vram 16 \
    --audio-driver none

  # Configure networking (Tarefa 0 §3.5: Adaptador 1 NAT + Adaptador 2 Host-only)
  VBoxManage modifyvm "${NAME}" \
    --nic1 nat \
    --nictype1 "${NIC_TYPE}" \
    --nic2 hostonly \
    --hostonlyadapter2 "${HOSTONLY_IF}" \
    --nictype2 "${NIC_TYPE}"

  # Create and attach a disk
  VBoxManage createmedium disk \
    --filename "${VBOX_DIR}/${NAME}/${NAME}.vdi" \
    --size "${DISK_SIZE}" \
    --format VDI

  # Add a SATA controller
  VBoxManage storagectl "${NAME}" \
    --name "SATA" \
    --add sata \
    --controller IntelAhci

  # Attach the disk
  VBoxManage storageattach "${NAME}" \
    --storagectl "SATA" \
    --port 0 \
    --device 0 \
    --type hdd \
    --medium "${VBOX_DIR}/${NAME}/${NAME}.vdi"

  # Add an IDE controller for the ISO
  VBoxManage storagectl "${NAME}" \
    --name "IDE" \
    --add ide

  # Attach the Talos ISO
  VBoxManage storageattach "${NAME}" \
    --storagectl "IDE" \
    --port 0 \
    --device 0 \
    --type dvddrive \
    --medium "${ISO_PATH}"

  # Reserva IP fixo na interface Host-only (NIC 2)
  VBoxManage dhcpserver modify --interface="${HOSTONLY_IF}" \
    --vm="${NAME}" \
    --nic=2 \
    --fixed-address="${FIXED_IP}"

  log_ok "VM criada: ${NAME} (RAM=${MEMORY}MB, vCPUs=${CPUS}, Disco=${DISK_SIZE}MB, IP=${FIXED_IP})"
}

create_scenario_vms() {
  log_step "Criando máquinas virtuais (modo: ${MODE})"

  local i
  if [[ "${MODE}" == "single" ]]; then
    create_talos_vm "${CP_NAMES[0]}" "${SINGLE_RAM}" "${SINGLE_CPUS}" "${SINGLE_DISK}" "${CP_IPS[0]}"
  else
    for i in "${!CP_NAMES[@]}"; do
      create_talos_vm "${CP_NAMES[$i]}" "${HA_CP_RAM}" "${HA_CP_CPUS}" "${HA_CP_DISK}" "${CP_IPS[$i]}"
    done
    for i in "${!WORKER_NAMES[@]}"; do
      create_talos_vm "${WORKER_NAMES[$i]}" "${HA_WORKER_RAM}" "${HA_WORKER_CPUS}" "${HA_WORKER_DISK}" "${WORKER_IPS[$i]}"
    done
  fi
}

# ------------------------------------------------------------------------------
# Seção 4 — Geração da configuração do cluster e configuração do talosconfig
# ------------------------------------------------------------------------------
generate_cluster_config() {
  log_step "Gerando arquivos de configuração do cluster em ${CLUSTER_DIR}"
  mkdir -p "${CLUSTER_DIR}"

  local sans_csv
  sans_csv=$(IFS=,; echo "${CP_IPS[*]}")
  if [[ ",${sans_csv}," != *",${CLUSTER_ENDPOINT_IP},"* ]]; then
    sans_csv="${CLUSTER_ENDPOINT_IP},${sans_csv}"
  fi

  if [[ -f "${CLUSTER_DIR}/controlplane.yaml" && -f "${CLUSTER_DIR}/worker.yaml" && -f "${TALOSCONFIG_PATH}" && "${FORCE_REGEN}" != "true" ]]; then
    log_warn "Arquivos de configuração já existem em ${CLUSTER_DIR}. Reutilizando (use --force para regerar)."
  else
    local force_flag=()
    if [[ "${FORCE_REGEN}" == "true" ]]; then
      force_flag=(--force)
    fi

    # Garante que etcd, kubelet e Flannel usem a rede Host-only (192.168.56.0/24)
    # em vez da interface NAT (10.0.2.15, isolada em cada VM do VirtualBox).
    local patch_node_ip
    patch_node_ip=$(printf 'apiVersion: v1alpha1\nkind: KubeNodeConfig\nnodeIP:\n  validSubnets:\n    - %s\n' "${HOSTONLY_SUBNET}")

    local patch_etcd_subnet
    patch_etcd_subnet="{\"cluster\":{\"etcd\":{\"advertisedSubnets\":[\"${HOSTONLY_SUBNET}\"]}}}"

    local patch_flannel
    patch_flannel=$(printf 'apiVersion: v1alpha1\nkind: KubeFlannelCNIConfig\nextraArgs:\n  - --iface-can-reach=%s\n' "${HOSTONLY_IP}")

    talosctl gen config "${CLUSTER_NAME}" \
      "https://${CLUSTER_ENDPOINT_IP}:6443" \
      --output "${CLUSTER_DIR}" \
      --additional-sans "${sans_csv}" \
      --config-patch "${patch_node_ip}" \
      --config-patch-control-plane "${patch_etcd_subnet}" \
      --config-patch-control-plane "${patch_flannel}" \
      "${force_flag[@]}"

    talosctl validate --config "${CLUSTER_DIR}/controlplane.yaml" --mode metal
    talosctl validate --config "${CLUSTER_DIR}/worker.yaml" --mode metal
    log_ok "Configurações geradas e validadas: controlplane.yaml, worker.yaml e talosconfig."
  fi

  export TALOSCONFIG="${TALOSCONFIG_PATH}"

  talosctl --talosconfig "${TALOSCONFIG_PATH}" config endpoint "${CP_IPS[@]}"
  talosctl --talosconfig "${TALOSCONFIG_PATH}" config node "${BOOTSTRAP_IP}"

  log_ok "TALOSCONFIG=${TALOSCONFIG}"
  log_ok "Endpoints configurados no talosconfig: ${CP_IPS[*]}"
}

# ------------------------------------------------------------------------------
# Seção 5 — Aplicação da configuração (Control Plane e Workers)
# ------------------------------------------------------------------------------
apply_node_configs() {
  log_step "Aplicando configurações do Talos nos nós"

  local i ip name
  local applied_ips=()

  for i in "${!CP_NAMES[@]}"; do
    name="${CP_NAMES[$i]}"
    ip="${CP_IPS[$i]}"

    wait_for_port "${ip}" 50000 "Talos (${name})" "${WAIT_TIMEOUT_BOOT}"

    if talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${ip}" --nodes "${ip}" version >/dev/null 2>&1; then
      log_warn "Nó Control Plane ${name} (${ip}) já está configurado. Pulando apply-config."
    else
      log_info "Aplicando controlplane.yaml em ${name} (${ip})..."
      talosctl apply-config \
        --insecure \
        --nodes "${ip}" \
        --file "${CLUSTER_DIR}/controlplane.yaml"
      log_ok "controlplane.yaml aplicado em ${name} (${ip})."
      applied_ips+=("${ip}")
    fi
  done

  for i in "${!WORKER_NAMES[@]}"; do
    name="${WORKER_NAMES[$i]}"
    ip="${WORKER_IPS[$i]}"

    wait_for_port "${ip}" 50000 "Talos (${name})" "${WAIT_TIMEOUT_BOOT}"

    if talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${ip}" --nodes "${ip}" version >/dev/null 2>&1; then
      log_warn "Nó Worker ${name} (${ip}) já está configurado. Pulando apply-config."
    else
      log_info "Aplicando worker.yaml em ${name} (${ip})..."
      talosctl apply-config \
        --insecure \
        --nodes "${ip}" \
        --file "${CLUSTER_DIR}/worker.yaml"
      log_ok "worker.yaml aplicado em ${name} (${ip})."
      applied_ips+=("${ip}")
    fi
  done

  # Aguarda os nós que receberam apply-config concluir instalação no disco + reboot
  for ip in "${CP_IPS[@]}" "${WORKER_IPS[@]}"; do
    local delay=0
    local aip
    for aip in "${applied_ips[@]}"; do
      if [[ "${aip}" == "${ip}" ]]; then
        delay=8
        break
      fi
    done
    wait_for_talos_authenticated "${ip}" "${WAIT_TIMEOUT_INSTALL}" "${delay}"
  done

  # Ejeta a ISO de todas as VMs já instaladas para evitar haltIfInstalled nos próximos boots (UEFI)
  log_step "Ejetando ISO do Talos das VMs (garantir boot pelo disco)"
  eject_scenario_isos false

  # Verificações da Seção 5.3
  log_step "Verificando comunicação com a API do Talos (porta 50000)"
  nc -vz "${BOOTSTRAP_IP}" 50000
  talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${BOOTSTRAP_IP}" --nodes "${BOOTSTRAP_IP}" get endpoints || true
}

# ------------------------------------------------------------------------------
# Seção 6 — Bootstrap do cluster e verificação de saúde
# ------------------------------------------------------------------------------
bootstrap_cluster() {
  log_step "Executando Bootstrap do cluster no nó Control Plane ${BOOTSTRAP_IP}"

  local bootstrap_out
  if bootstrap_out=$(talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${BOOTSTRAP_IP}" --nodes "${BOOTSTRAP_IP}" bootstrap 2>&1); then
    log_ok "Bootstrap executado com sucesso em ${BOOTSTRAP_IP}."
  elif echo "${bootstrap_out}" | grep -qiE "already|not empty"; then
    log_warn "Bootstrap já havia sido executado anteriormente. Continuando..."
  else
    log_error "Falha no bootstrap: ${bootstrap_out}"
    print_diagnostics
    exit 1
  fi

  wait_for_port "${CLUSTER_ENDPOINT_IP}" 6443 "Kubernetes API Server" "${WAIT_TIMEOUT_INSTALL}"
  verify_cluster_health
}

# ------------------------------------------------------------------------------
# Seção 7 — Geração e verificação do kubeconfig
# ------------------------------------------------------------------------------
generate_kubeconfig() {
  log_step "Gerando e configurando kubeconfig em ${KUBECONFIG_PATH}"

  talosctl --talosconfig "${TALOSCONFIG_PATH}" \
    --endpoints "${BOOTSTRAP_IP}" \
    --nodes "${BOOTSTRAP_IP}" \
    kubeconfig "${KUBECONFIG_PATH}" \
    --merge=false \
    --force

  ensure_kubeconfig_endpoint
}

# ------------------------------------------------------------------------------
# Limpeza / remoção das VMs do cenário selecionado (--destroy)
# ------------------------------------------------------------------------------
destroy_cluster() {
  log_step "Removendo VMs do cenário '${MODE}'"

  local name
  for name in "${ALL_VMS[@]}"; do
    if vm_exists "${name}"; then
      if vm_is_running "${name}"; then
        log_info "Desligando VM '${name}'..."
        VBoxManage controlvm "${name}" poweroff >/dev/null 2>&1 || true
        sleep 2
      fi

      VBoxManage dhcpserver modify --interface="${HOSTONLY_IF}" \
        --vm="${name}" \
        --nic=2 \
        --remove-config >/dev/null 2>&1 || true

      log_info "Removendo VM '${name}' e discos associados..."
      VBoxManage unregistervm "${name}" --delete >/dev/null
      cleanup_orphaned_vm_files "${name}" || true
      log_ok "VM '${name}' removida."
    elif cleanup_orphaned_vm_files "${name}"; then
      log_ok "Arquivos residuais da VM não registrada '${name}' removidos."
    else
      log_info "VM '${name}' não encontrada (nada a remover)."
    fi
  done

  log_ok "Limpeza das VMs concluída. (Arquivos em ${CLUSTER_DIR} preservados; remova manualmente se desejar.)"
}

# ------------------------------------------------------------------------------
# Fluxo principal
# ------------------------------------------------------------------------------
main() {
  parse_args "$@"
  init_topology

  if [[ "${DESTROY_MODE}" == "true" ]]; then
    destroy_cluster
    exit 0
  fi

  check_prerequisites curl
  check_conflicting_running_vms

  if [[ "${SKIP_VM_CREATE}" != "true" ]]; then
    ensure_talos_iso
    setup_hostonly_network
    create_scenario_vms
    start_scenario_vms
  else
    log_step "Pulando criação de VMs e rede (--skip-vm-create)"
  fi

  generate_cluster_config
  apply_node_configs
  bootstrap_cluster
  generate_kubeconfig
  validate_cluster
  configure_control_plane_taint

  if [[ "${STOP_AFTER_SETUP}" == "true" ]]; then
    stop_scenario_vms
    log_ok "Setup do cenário '${MODE}' concluído e VMs desligadas. Use './start.sh --mode ${MODE}' para iniciar."
  else
    print_summary "Setup (Tarefa 0) concluído com sucesso!"
  fi
}

main "$@"
