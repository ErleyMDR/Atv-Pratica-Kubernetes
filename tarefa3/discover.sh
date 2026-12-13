#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# tarefa3/discover.sh — Tarefa 3 (Atividade 1): Inspeção da CNI nativa (Flannel)
#
# Executa os comandos de descoberta da pilha de rede do Flannel + kube-proxy no
# Kubernetes e interfaces/rotas via API do Talos Linux, salvando os resultados
# e as anotações para a apostila em um relatório Markdown.
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=../common.sh
source "${REPO_ROOT}/common.sh"

TARGET_NODE_IP=""
OUT_FILE=""

usage() {
  cat <<EOF
Uso: $(basename "$0") [opções]

Inspeciona a CNI nativa (Flannel) e o kube-proxy rodando sobre o Talos Linux
e gera um relatório Markdown com saídas reais e destaques para a apostila.

Opções:
  -m, --mode <single|ha>  Cenário alvo (se omitido, detecta automaticamente)
      --node-ip <ip>      IP do nó para talosctl get links/routes
                          (padrão: primeiro Worker ativo em HA, ou 192.168.56.101 em single)
      --out-file <path>   Caminho do arquivo Markdown de saída
                          (padrão: tarefa3/logs/<modo>-YYYYMMDD-HHMMSS/descoberta_cni_flannel.md)
  -h, --help              Exibe esta ajuda

Exemplos:
  ./$(basename "$0")
  ./$(basename "$0") -m ha --node-ip 192.168.56.212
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
      --node-ip)
        TARGET_NODE_IP="${2:?Faltou IP para --node-ip}"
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
}

resolve_target_node_ip() {
  if [[ -n "${TARGET_NODE_IP}" ]]; then
    return 0
  fi

  if [[ "${MODE}" == "single" ]]; then
    TARGET_NODE_IP="${SINGLE_VM_IP}"
    return 0
  fi

  # Em HA, prefere 192.168.56.212 se estiver ativo (ou o primeiro Worker ativo; fallback CP1)
  if vm_is_running "talos-worker-2"; then
    TARGET_NODE_IP="192.168.56.212"
    return 0
  fi

  local idx
  for idx in "${!WORKER_NAMES[@]}"; do
    if vm_is_running "${WORKER_NAMES[$idx]}"; then
      TARGET_NODE_IP="${WORKER_IPS[$idx]}"
      return 0
    fi
  done

  TARGET_NODE_IP="${CP_IPS[0]}"
}

main() {
  parse_args "$@"
  check_prerequisites
  detect_or_validate_scenario
  ensure_cluster_accessible
  resolve_target_node_ip

  local target_vm target_node
  target_vm=$(get_vm_for_ip "${TARGET_NODE_IP}" || echo "desconhecida")
  target_node=$(get_k8s_node_by_ip "${TARGET_NODE_IP}")

  if [[ -z "${OUT_FILE}" ]]; then
    local run_dir="${SCRIPT_DIR}/logs/${MODE}-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "${run_dir}"
    OUT_FILE="${run_dir}/descoberta_cni_flannel.md"
  else
    mkdir -p "$(dirname "${OUT_FILE}")"
  fi

  log_step "1/5 — Inspecionando DaemonSets e Pods do Flannel e kube-proxy"
  local out_ds_pods
  out_ds_pods=$(kubectl get ds,pods -n kube-system -l 'k8s-app in (flannel,kube-proxy)' -o wide 2>&1 || true)
  echo "${out_ds_pods}"

  log_step "2/5 — Inspecionando ConfigMap kube-flannel-cfg (CIDR e backend VXLAN)"
  local out_flannel_cm
  out_flannel_cm=$(kubectl get cm kube-flannel-cfg -n kube-system -o yaml 2>&1 || true)
  log_ok "ConfigMap kube-flannel-cfg capturado."

  log_step "3/5 — Inspecionando sub-redes /24 (podCIDR) alocadas por nó"
  local out_pod_cidrs
  out_pod_cidrs=$(kubectl get nodes -o custom-columns=NODE:.metadata.name,INTERNAL-IP:.status.addresses[0].address,POD-CIDR:.spec.podCIDR 2>&1 || true)
  echo "${out_pod_cidrs}"

  log_step "4/5 — Inspecionando interfaces virtuais (flannel.1, cni0, veth*) no Talos (${TARGET_NODE_IP} / ${target_vm})"
  local out_talos_links
  out_talos_links=$(talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${TARGET_NODE_IP}" --nodes "${TARGET_NODE_IP}" get links 2>&1 || true)
  log_ok "Interfaces (talosctl get links) capturadas."

  log_step "5/5 — Inspecionando tabela de rotas do Flannel no Talos (${TARGET_NODE_IP} / ${target_vm})"
  local out_talos_routes
  out_talos_routes=$(talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${TARGET_NODE_IP}" --nodes "${TARGET_NODE_IP}" get routes 2>&1 || true)
  log_ok "Rotas (talosctl get routes) capturadas."

  # Extrai resumo dos CIDRs reais para enriquecer o destaque
  local cidrs_inline
  cidrs_inline=$(echo "${out_pod_cidrs}" | awk 'NR>1 && $3 != "" {printf "%s`%s`", (n++ ? ", " : ""), $3}' || true)

  log_step "Gravando relatório Markdown em ${OUT_FILE}"
  cat > "${OUT_FILE}" <<EOF
# Descoberta da CNI Nativa (Flannel) no Talos Linux — Tarefa 3

- **Data da coleta:** $(date -Is)
- **Cenário:** \`${MODE}\` (\`${CLUSTER_NAME}\`)
- **Nó inspecionado via Talos API:** \`${target_node:-N/A}\` · VM \`${target_vm}\` (\`${TARGET_NODE_IP}\`)

---

## O que destacar na apostila

- **Cada nó recebe uma sub-rede exclusiva** dentro de \`10.244.0.0/16\` (ex.: \`10.244.1.0/24\`, \`10.244.4.0/24\`, \`10.244.5.0/24\`${cidrs_inline:+; no cluster atual: ${cidrs_inline}}).
- **A bridge local \`cni0\` conecta os Pods locais (\`veth*\`)**, enquanto a interface **\`flannel.1\` encapsula pacotes em VXLAN (UDP 4789)** e envia pela rede Host-only (\`192.168.56.0/24\`) até os outros nós.
- **Mesmo sem shell/SSH no Talos** (arquitetura imutável e minimalista), os comandos **\`talosctl get links\`** e **\`talosctl get routes\`** expõem toda a pilha de rede diretamente via API.

---

## 1. DaemonSets e Pods do Flannel e \`kube-proxy\`

Comando executado:
\`\`\`bash
kubectl get ds,pods -n kube-system -l 'k8s-app in (flannel,kube-proxy)' -o wide
\`\`\`

Saída:
\`\`\`text
${out_ds_pods}
\`\`\`

---

## 2. Configuração do Flannel (\`kube-flannel-cfg\`) — CIDR e VXLAN

Comando executado:
\`\`\`bash
kubectl get cm kube-flannel-cfg -n kube-system -o yaml
\`\`\`

Saída:
\`\`\`yaml
${out_flannel_cm}
\`\`\`

---

## 3. Sub-redes \`podCIDR\` por Nó

Comando executado:
\`\`\`bash
kubectl get nodes -o custom-columns=NODE:.metadata.name,INTERNAL-IP:.status.addresses[0].address,POD-CIDR:.spec.podCIDR
\`\`\`

Saída:
\`\`\`text
${out_pod_cidrs}
\`\`\`

---

## 4. Interfaces Virtuais no Talos (\`flannel.1\`, \`cni0\`, \`veth*\`)

Comando executado:
\`\`\`bash
talosctl get links --nodes ${TARGET_NODE_IP}
\`\`\`

Saída:
\`\`\`text
${out_talos_links}
\`\`\`

---

## 5. Tabela de Rotas no Talos (Roteamento entre Sub-redes de Pods)

Comando executado:
\`\`\`bash
talosctl get routes --nodes ${TARGET_NODE_IP}
\`\`\`

Saída:
\`\`\`text
${out_talos_routes}
\`\`\`
EOF

  log_ok "Relatório salvo em: ${OUT_FILE}"
}

main "$@"
