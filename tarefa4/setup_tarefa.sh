#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# tarefa4/setup_tarefa.sh — Tarefa 4: Inventário, Dry-Run K8s e Plano de Upgrade Talos
#
# Responsabilidades:
#   1. Verificar o cenário ativo (single ou ha) e listar a versão atual de
#      Kubernetes e Talos Linux de cada nó
#   2. Executar dry-run do upgrade do Kubernetes (talosctl upgrade-k8s --dry-run)
#   3. Validar quais nós precisarão passar por kubectl drain + talosctl upgrade
#      e em qual ordem segura de execução, gravando plano_upgrade.md
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=../common.sh
source "${REPO_ROOT}/common.sh"

TARGET_K8S_VERSION="${TARGET_K8S_VERSION:-1.37.2}"
TARGET_TALOS_VERSION="${TARGET_TALOS_VERSION:-v1.15.0-rc.0}"
OUT_FILE=""

usage() {
  cat <<EOF
Uso: $(basename "$0") [opções]

Inspeciona as versões atuais de Kubernetes e Talos Linux em cada nó, executa
o dry-run de upgrade do Kubernetes e define quais nós precisam de drain +
upgrade do Talos e sua ordem segura de execução.

Opções:
  -m, --mode <single|ha>     Cenário alvo (se omitido, detecta automaticamente)
      --k8s-version <ver>    Versão alvo do Kubernetes (padrão: 1.37.2)
      --talos-version <ver>  Versão alvo do Talos Linux (padrão: v1.15.0-rc.0)
      --out-file <path>      Arquivo Markdown do plano gerado
                             (padrão: tarefa4/logs/<modo>-YYYYMMDD-HHMMSS/plano_upgrade.md)
  -h, --help                 Exibe esta ajuda

Exemplos:
  ./$(basename "$0")
  ./$(basename "$0") -m ha --k8s-version 1.37.2 --talos-version v1.15.0-rc.0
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
      --out-file)
        OUT_FILE="${2:?Faltou caminho para --out-file}"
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

main() {
  parse_args "$@"
  check_prerequisites
  detect_or_validate_scenario
  ensure_cluster_accessible
  build_ordered_upgrade_queue

  local target_image
  target_image=$(get_default_talos_installer_image "${TARGET_TALOS_VERSION}")

  if [[ -z "${OUT_FILE}" ]]; then
    local run_dir="${SCRIPT_DIR}/logs/${MODE}-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "${run_dir}"
    OUT_FILE="${run_dir}/plano_upgrade.md"
  else
    mkdir -p "$(dirname "${OUT_FILE}")"
  fi

  local pv_nodes
  pv_nodes=$(get_local_pv_nodes)

  log_step "Inventariando versões atuais de Kubernetes e Talos Linux e definindo ordem de upgrade"
  printf "\n%-4s %-15s %-16s %-14s %-10s %-10s %-8s %-14s\n" \
    "ORD" "VM" "IP" "NODE K8S" "K8S ATUAL" "TALOS" "PV LOCAL" "PRECISA UPGRADE?"
  printf "%s\n" "--------------------------------------------------------------------------------------------------"

  local table_md_rows=""
  local k8s_needs_upgrade="false"
  local talos_pending_count=0
  local i vm ip k8s_node role k8s_ver talos_ver has_pv action_note

  for i in "${!ORDERED_UPGRADE_VMS[@]}"; do
    vm="${ORDERED_UPGRADE_VMS[$i]}"
    ip="${ORDERED_UPGRADE_IPS[$i]}"
    k8s_node=$(get_k8s_node_by_ip "${ip}")

    if is_control_plane_vm "${vm}"; then
      role="control-plane"
    else
      role="worker"
    fi

    if [[ -n "${k8s_node}" ]]; then
      k8s_ver=$(get_node_k8s_version "${k8s_node}")
    else
      k8s_ver="N/A"
    fi

    talos_ver=$(get_node_talos_version "${ip}")
    talos_ver="${talos_ver:-indisponivel}"

    if [[ -n "${k8s_node}" ]] && echo "${pv_nodes}" | grep -qx "${k8s_node}"; then
      has_pv="Sim"
    else
      has_pv="Nao"
    fi

    if [[ "${k8s_ver}" != "v${TARGET_K8S_VERSION}" ]]; then
      k8s_needs_upgrade="true"
    fi

    if [[ "${talos_ver}" == "${TARGET_TALOS_VERSION}" ]]; then
      action_note="Nao (ja em ${TARGET_TALOS_VERSION})"
    elif [[ "${talos_ver}" == "indisponivel" ]]; then
      action_note="Verificar VM/API"
      talos_pending_count=$((talos_pending_count + 1))
    else
      if [[ "${has_pv}" == "Sim" ]]; then
        action_note="Sim (drain pausa PV local)"
      else
        action_note="Sim (drain -> upgrade)"
      fi
      talos_pending_count=$((talos_pending_count + 1))
    fi

    printf "%-4s %-15s %-16s %-14s %-10s %-10s %-8s %-14s\n" \
      "$((i + 1))" "${vm}" "${ip}" "${k8s_node:-N/A}" "${k8s_ver}" "${talos_ver}" "${has_pv}" "${action_note}"

    table_md_rows+="| $((i + 1)) | \`${vm}\` (\`${role}\`) | \`${ip}\` | \`${k8s_node:-N/A}\` | \`${k8s_ver}\` | \`${talos_ver}\` | ${has_pv} | ${action_note} |"$'\n'
  done

  echo ""
  if [[ "${k8s_needs_upgrade}" == "true" ]]; then
    log_warn "Há nó(s) com versão Kubernetes diferente de v${TARGET_K8S_VERSION} (upgrade-k8s necessário)."
  else
    log_ok "Todos os nós já estão no Kubernetes v${TARGET_K8S_VERSION} (upgrade-k8s será idempotente)."
  fi

  if (( talos_pending_count > 0 )); then
    log_info "${talos_pending_count} nó(s) precisam passar por drain + talosctl upgrade para ${TARGET_TALOS_VERSION}."
  else
    log_ok "Todos os nós já estão no Talos ${TARGET_TALOS_VERSION}."
  fi

  log_step "Executando dry-run do upgrade do Kubernetes (talosctl upgrade-k8s --to ${TARGET_K8S_VERSION} --dry-run)"
  local dry_run_out=""
  local dry_run_status="OK"
  if dry_run_out=$(talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${BOOTSTRAP_IP}" --nodes "${BOOTSTRAP_IP}" upgrade-k8s --to "${TARGET_K8S_VERSION}" --dry-run 2>&1); then
    echo "${dry_run_out}"
    log_ok "Dry-run do upgrade Kubernetes concluído sem erros."
  else
    dry_run_status="FALHOU (verifique saída abaixo)"
    echo "${dry_run_out}"
    log_warn "talosctl upgrade-k8s --dry-run retornou erro (pode ser esperado se o cluster já está em v${TARGET_K8S_VERSION} ou sem saída para versão alvo)."
  fi

  log_step "Gerando plano de execução em ${OUT_FILE}"
  cat > "${OUT_FILE}" <<EOF
# Plano de Upgrade e Manutenção — Tarefa 4

- **Data da inspeção:** $(date -Is)
- **Cenário:** \`${MODE}\` (\`${CLUSTER_NAME}\`)
- **Kubernetes alvo:** \`v${TARGET_K8S_VERSION}\` (Upgrade necessário: \`${k8s_needs_upgrade}\`)
- **Talos Linux alvo:** \`${TARGET_TALOS_VERSION}\` (Nós pendentes: \`${talos_pending_count}\`)
- **Imagem de upgrade sugerida:** \`${target_image}\`

---

## 1. Inventário Atual e Ordem Segura de Execução (\`drain\` + \`upgrade\`)

> **Critério de ordenação:** Workers sem volume local \`local-path\` primeiro (mantém zero downtime inclusive do banco Postgres) → Workers com PV local → Control Planes secundários → Control Plane bootstrap por último (mantendo quórum do \`etcd\`).

| Ordem | VM (Papel) | IP Host-only | Nó Kubernetes | K8s Atual | Talos Atual | PV Local | Ação Planejada |
|---:|---|---|---|---|---|---|---|
${table_md_rows}
---

## 2. Resultado do \`talosctl upgrade-k8s --dry-run\` (Status: ${dry_run_status})

Comando executado:
\`\`\`bash
talosctl upgrade-k8s --nodes ${BOOTSTRAP_IP} --to ${TARGET_K8S_VERSION} --dry-run
\`\`\`

Saída:
\`\`\`text
${dry_run_out}
\`\`\`

---

## 3. Próximo Passo

Execute o script de orquestração (que inicia o monitor de 0 downtime em processo paralelo, atualiza o K8s se necessário e realiza o upgrade do Talos nó a nó com pausa de confirmação após o 1º nó):

\`\`\`bash
${SCRIPT_DIR}/exec_tarefa.sh --mode ${MODE} --k8s-version ${TARGET_K8S_VERSION} --talos-version ${TARGET_TALOS_VERSION}
\`\`\`
EOF

  log_ok "Plano salvo em: ${OUT_FILE}"
}

main "$@"
