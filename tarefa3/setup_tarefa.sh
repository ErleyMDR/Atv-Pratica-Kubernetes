#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# tarefa3/setup_tarefa.sh — Tarefa 3: Traefik Ingress Controller (Helm) + Apps + Ingress
#
# Responsabilidades:
#   1. Instalar Traefik via Helm (NodePort 30080/30443) e aguardar Pod Ready
#   2. Verificar e exibir Service (traefik) e IngressClass
#   3. Aplicar apps-clusterip.yaml (app-web, app-api + ClusterIP Services)
#      e apps-ingress.yaml (/web e /api)
#   4. Validar resultados com rollout status, get e describe
#
# Idempotente: verifica recursos existentes antes de reinstalar/reaplicar
# (use --force para forçar upgrade/reaplicação).
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=../common.sh
source "${REPO_ROOT}/common.sh"

NAMESPACE="${NAMESPACE:-default}"
TRAEFIK_NAMESPACE="${TRAEFIK_NAMESPACE:-traefik}"
HTTP_NODEPORT="${HTTP_NODEPORT:-30080}"
HTTPS_NODEPORT="${HTTPS_NODEPORT:-30443}"
SETUP_TIMEOUT="${SETUP_TIMEOUT:-180}"
FORCE_APPLY="false"
CLEANUP_MODE="false"
CLEANUP_ALL="false"

APPS_YAML="${SCRIPT_DIR}/apps-clusterip.yaml"
INGRESS_YAML="${SCRIPT_DIR}/apps-ingress.yaml"

usage() {
  cat <<EOF
Uso: $(basename "$0") [opções]

Instala o Traefik Ingress Controller via Helm e implanta as aplicações
app-web (/web) e app-api (/api) com roteamento Ingress (Tarefa 3).

Opções:
  -m, --mode <single|ha>    Cenário alvo (se omitido, detecta automaticamente)
  -n, --namespace <ns>      Namespace das aplicações e Ingress (padrão: default)
      --http-port <porta>   Porta NodePort HTTP do Traefik (padrão: 30080)
      --https-port <porta>  Porta NodePort HTTPS do Traefik (padrão: 30443)
      --timeout <seg>       Timeout de rollout (padrão: 180)
      --force               Força helm upgrade e reaplicação dos manifestos YAML
      --cleanup             Remove apps-ingress.yaml e apps-clusterip.yaml
      --cleanup-all         Remove apps/Ingress + desinstala Traefik via Helm
  -h, --help                Exibe esta ajuda

Exemplos:
  ./$(basename "$0")
  ./$(basename "$0") -m ha --force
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
      --http-port)
        HTTP_NODEPORT="${2:?Faltou porta para --http-port}"
        shift 2
        ;;
      --https-port)
        HTTPS_NODEPORT="${2:?Faltou porta para --https-port}"
        shift 2
        ;;
      --timeout)
        SETUP_TIMEOUT="${2:?Faltou valor para --timeout}"
        shift 2
        ;;
      --force)
        FORCE_APPLY="true"
        shift
        ;;
      --cleanup)
        CLEANUP_MODE="true"
        shift
        ;;
      --cleanup-all)
        CLEANUP_MODE="true"
        CLEANUP_ALL="true"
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

cleanup_tarefa3() {
  log_step "Removendo Ingress e aplicações da Tarefa 3 (namespace: ${NAMESPACE})"
  kubectl delete -n "${NAMESPACE}" -f "${INGRESS_YAML}" --ignore-not-found
  kubectl delete -n "${NAMESPACE}" -f "${APPS_YAML}" --ignore-not-found

  if [[ "${CLEANUP_ALL}" == "true" ]]; then
    log_step "Desinstalando Traefik via Helm (namespace: ${TRAEFIK_NAMESPACE})"
    if helm status traefik -n "${TRAEFIK_NAMESPACE}" >/dev/null 2>&1; then
      helm uninstall traefik -n "${TRAEFIK_NAMESPACE}"
    fi
    kubectl delete namespace "${TRAEFIK_NAMESPACE}" --ignore-not-found
  fi

  log_ok "Limpeza da Tarefa 3 concluída."
}

ensure_namespace_exists() {
  if [[ "${NAMESPACE}" != "default" ]] && ! kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1; then
    log_info "Criando namespace '${NAMESPACE}'..."
    kubectl create namespace "${NAMESPACE}"
  fi
}

setup_traefik_helm() {
  log_step "Instalando/validando Traefik Ingress Controller via Helm"

  local release_exists="false"
  if helm status traefik -n "${TRAEFIK_NAMESPACE}" >/dev/null 2>&1; then
    release_exists="true"
  fi

  if [[ "${release_exists}" == "true" && "${FORCE_APPLY}" != "true" ]]; then
    log_ok "Release Helm 'traefik' já está instalada no namespace '${TRAEFIK_NAMESPACE}'. Pulando install (use --force para upgrade)."
  else
    log_info "Configurando repositório Helm oficial do Traefik..."
    if ! helm repo list 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "traefik"; then
      helm repo add traefik https://traefik.github.io/charts
    fi
    helm repo update traefik

    log_info "Executando helm upgrade --install traefik (NodePort HTTP=${HTTP_NODEPORT}, HTTPS=${HTTPS_NODEPORT})..."
    helm upgrade --install traefik traefik/traefik \
      --namespace "${TRAEFIK_NAMESPACE}" \
      --create-namespace \
      --set service.spec.type=NodePort \
      --set "ports.web.nodePort=${HTTP_NODEPORT}" \
      --set "ports.websecure.nodePort=${HTTPS_NODEPORT}"
  fi

  log_info "Aguardando Deployment 'traefik' ficar Ready..."
  kubectl rollout status deployment/traefik -n "${TRAEFIK_NAMESPACE}" --timeout="${SETUP_TIMEOUT}s"

  log_step "Verificando Service do Traefik e IngressClass"
  kubectl get pods,svc -n "${TRAEFIK_NAMESPACE}" -o wide
  echo ""
  kubectl get ingressclass

  if ! kubectl get ingressclass traefik >/dev/null 2>&1; then
    log_error "IngressClass 'traefik' não encontrada após instalação."
    exit 1
  fi
  log_ok "Traefik operacional e IngressClass 'traefik' registrada."
}

setup_apps_and_ingress() {
  log_step "Implantando aplicações ClusterIP (apps-clusterip.yaml) em '${NAMESPACE}'"

  local web_ok="false" api_ok="false" svc_web_ok="false" svc_api_ok="false"
  kubectl get deployment app-web -n "${NAMESPACE}" >/dev/null 2>&1 && web_ok="true"
  kubectl get deployment app-api -n "${NAMESPACE}" >/dev/null 2>&1 && api_ok="true"
  kubectl get service app-web-svc -n "${NAMESPACE}" >/dev/null 2>&1 && svc_web_ok="true"
  kubectl get service app-api-svc -n "${NAMESPACE}" >/dev/null 2>&1 && svc_api_ok="true"

  if [[ "${web_ok}" == "true" && "${api_ok}" == "true" && "${svc_web_ok}" == "true" && "${svc_api_ok}" == "true" && "${FORCE_APPLY}" != "true" ]]; then
    log_ok "Deployments e Services (app-web / app-api) já existem. Pulando apply (use --force para reaplicar)."
  else
    log_info "Aplicando ${APPS_YAML}..."
    kubectl apply -n "${NAMESPACE}" -f "${APPS_YAML}"
  fi

  log_step "Configurando rotas de Ingress (apps-ingress.yaml) em '${NAMESPACE}'"
  if kubectl get ingress apps-ingress -n "${NAMESPACE}" >/dev/null 2>&1 && [[ "${FORCE_APPLY}" != "true" ]]; then
    log_ok "Ingress 'apps-ingress' já existe. Pulando apply (use --force para reaplicar)."
  else
    log_info "Aplicando ${INGRESS_YAML}..."
    kubectl apply -n "${NAMESPACE}" -f "${INGRESS_YAML}"
  fi

  log_step "Validando rollout das aplicações, Services, Endpoints e Ingress"
  kubectl rollout status deployment/app-web -n "${NAMESPACE}" --timeout="${SETUP_TIMEOUT}s"
  kubectl rollout status deployment/app-api -n "${NAMESPACE}" --timeout="${SETUP_TIMEOUT}s"

  echo ""
  kubectl get pods,svc,endpoints -n "${NAMESPACE}" -l 'app in (app-web,app-api)' -o wide
  echo ""
  kubectl get ingress apps-ingress -n "${NAMESPACE}"
  echo ""
  kubectl describe ingress apps-ingress -n "${NAMESPACE}"

  cat <<EOF

======================================================================
 Setup da Tarefa 3 concluído! (Cenário: ${MODE})
======================================================================
 Namespace:     ${NAMESPACE}
 Ingress:       apps-ingress (class: traefik)
 NodePort HTTP: ${HTTP_NODEPORT} (ex.: http://${BOOTSTRAP_IP}:${HTTP_NODEPORT}/api e /web)

 Próximos passos:
   ${SCRIPT_DIR}/discover.sh --mode ${MODE}   # Inspecionar CNI Flannel e gerar .md
   ${SCRIPT_DIR}/exec_tarefa.sh --mode ${MODE} # Menu interativo de load balancing
======================================================================
EOF
}

main() {
  parse_args "$@"
  check_prerequisites helm curl
  detect_or_validate_scenario
  ensure_cluster_accessible

  if [[ "${CLEANUP_MODE}" == "true" ]]; then
    cleanup_tarefa3
    exit 0
  fi

  ensure_namespace_exists
  setup_traefik_helm
  setup_apps_and_ingress
}

main "$@"
