#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# tarefa1/setup_tarefa.sh — Tarefa 1: Deployment Nginx e escalação para 3 réplicas
#
# Pré-requisito: o cenário (single ou ha) já deve ter sido inicializado com
# ../start.sh. Este script detecta ou valida o cenário ativo, cria o Deployment
# nginx-web e o escala para 3 réplicas via kubectl.
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common_tarefa.sh
source "${SCRIPT_DIR}/common_tarefa.sh"

DEPLOYMENT_NAME="nginx-web"
NAMESPACE="${NAMESPACE:-default}"
REPLICAS="${REPLICAS:-3}"
FAST_EVICTION="false"
CLEANUP_MODE="false"

usage() {
  cat <<EOF
Uso: $(basename "$0") [opções]

Cria o Deployment '${DEPLOYMENT_NAME}' (Nginx) e escala para ${REPLICAS} réplicas
em um cluster já inicializado via ./start.sh.

Opções:
  -m, --mode <single|ha>  Cenário alvo (se omitido, detecta automaticamente pelas VMs ativas)
  -n, --namespace <ns>    Namespace Kubernetes (padrão: default)
      --replicas <N>      Quantidade de réplicas do Deployment (padrão: 3)
      --fast-eviction     Reduz tolerationSeconds (not-ready/unreachable) para 15s
                          (útil para acelerar a demonstração de self-healing no modo HA)
      --cleanup           Remove o Deployment '${DEPLOYMENT_NAME}' do namespace escolhido
  -h, --help              Exibe esta ajuda

Exemplos:
  ./$(basename "$0")                      # Detecta cenário, cria Deployment e escala para 3 réplicas
  ./$(basename "$0") -m ha --fast-eviction
  ./$(basename "$0") --cleanup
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
      --replicas)
        REPLICAS="${2:?Faltou valor para --replicas}"
        shift 2
        ;;
      --fast-eviction)
        FAST_EVICTION="true"
        shift
        ;;
      --cleanup)
        CLEANUP_MODE="true"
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

  if ! [[ "${REPLICAS}" =~ ^[0-9]+$ ]] || (( REPLICAS < 1 )); then
    log_error "Quantidade de réplicas inválida: '${REPLICAS}' (use um inteiro >= 1)."
    exit 1
  fi
}

cleanup_deployment() {
  log_step "Removendo Deployment '${DEPLOYMENT_NAME}' do namespace '${NAMESPACE}'"
  kubectl delete deployment "${DEPLOYMENT_NAME}" -n "${NAMESPACE}" --ignore-not-found
  log_ok "Limpeza da Tarefa 1 concluída."
}

deploy_and_scale_nginx() {
  if [[ "${NAMESPACE}" != "default" ]]; then
    if ! kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1; then
      log_info "Criando namespace '${NAMESPACE}'..."
      kubectl create namespace "${NAMESPACE}"
    fi
  fi

  log_step "Aplicando manifesto do Deployment '${DEPLOYMENT_NAME}' (${SCRIPT_DIR}/nginx-deployment.yaml)"
  kubectl apply -n "${NAMESPACE}" -f "${SCRIPT_DIR}/nginx-deployment.yaml"

  if [[ "${FAST_EVICTION}" == "true" ]]; then
    log_info "Aplicando tolerationSeconds=15 para eviction rápida (not-ready/unreachable)..."
    kubectl patch deployment "${DEPLOYMENT_NAME}" -n "${NAMESPACE}" --type=strategic -p '{
      "spec": {
        "template": {
          "spec": {
            "tolerations": [
              {
                "key": "node.kubernetes.io/not-ready",
                "operator": "Exists",
                "effect": "NoExecute",
                "tolerationSeconds": 15
              },
              {
                "key": "node.kubernetes.io/unreachable",
                "operator": "Exists",
                "effect": "NoExecute",
                "tolerationSeconds": 15
              }
            ]
          }
        }
      }
    }'
  fi

  log_step "Escalando Deployment '${DEPLOYMENT_NAME}' para ${REPLICAS} réplicas"
  kubectl scale deployment "${DEPLOYMENT_NAME}" -n "${NAMESPACE}" --replicas="${REPLICAS}"

  log_info "Aguardando rollout concluir (${REPLICAS}/${REPLICAS} réplicas prontas)..."
  kubectl rollout status "deployment/${DEPLOYMENT_NAME}" -n "${NAMESPACE}" --timeout=180s

  log_step "Estado atual do Deployment, ReplicaSet e Pods"
  kubectl get deployment,replicaset,pods -n "${NAMESPACE}" -l app=nginx-web -o wide

  cat <<EOF

======================================================================
 Setup da Tarefa 1 concluído! (Cenário: ${MODE})
======================================================================
 Namespace:  ${NAMESPACE}
 Deployment: ${DEPLOYMENT_NAME} (${REPLICAS} réplicas)
 KUBECONFIG: ${KUBECONFIG_PATH}

 Próximo passo — executar simulação de falha e coleta de métricas:
   ${SCRIPT_DIR}/exec_tarefa.sh --mode ${MODE} --namespace ${NAMESPACE}
======================================================================
EOF
}

main() {
  parse_args "$@"
  check_prerequisites
  detect_or_validate_scenario
  ensure_cluster_accessible

  if [[ "${CLEANUP_MODE}" == "true" ]]; then
    cleanup_deployment
    exit 0
  fi

  deploy_and_scale_nginx
}

main "$@"
