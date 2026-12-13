#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# tarefa2/setup_tarefa.sh — Tarefa 2: StorageClass (Talos) + ConfigMap/Secret + Postgres
#
# Responsabilidades:
#   1. Configurar driver de armazenamento padrão do Talos (storage/kustomization.yaml)
#   2. Aplicar ConfigMap e Secret do Postgres (postgres/postgres-config-secret.yaml)
#   3. Criar PVC e Deployment do Postgres com envFrom (postgres/postgres-deployment.yaml)
#   4. Validar PVC Bound, Pod 1/1 Running, variáveis injetadas e pg_isready
#
# Idempotente: verifica se cada recurso já existe antes de aplicar (use --force
# para reaplicar os manifestos).
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=../common.sh
source "${REPO_ROOT}/common.sh"

NAMESPACE="${NAMESPACE:-default}"
FORCE_APPLY="false"
CLEANUP_MODE="false"
CLEANUP_ALL="false"
SETUP_TIMEOUT="${SETUP_TIMEOUT:-180}"

STORAGE_DIR="${SCRIPT_DIR}/storage"
CONFIG_SECRET_YAML="${SCRIPT_DIR}/postgres/postgres-config-secret.yaml"
POSTGRES_DEPLOY_YAML="${SCRIPT_DIR}/postgres/postgres-deployment.yaml"

usage() {
  cat <<EOF
Uso: $(basename "$0") [opções]

Configura o ambiente da Tarefa 2 (local-path-provisioner, ConfigMap/Secret,
PVC e PostgreSQL) em um cluster já inicializado via ./start.sh.

Opções:
  -m, --mode <single|ha>  Cenário alvo (se omitido, detecta automaticamente)
  -n, --namespace <ns>    Namespace do PostgreSQL (padrão: default)
      --force             Reaplica manifestos mesmo se os recursos já existirem
      --timeout <seg>     Timeout para espera de Provisioner/PVC/Postgres (padrão: 180)
      --cleanup           Remove Deployment, PVC, ConfigMap e Secret do PostgreSQL
      --cleanup-all       Remove tudo do PostgreSQL + local-path-storage
  -h, --help              Exibe esta ajuda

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
      --force)
        FORCE_APPLY="true"
        shift
        ;;
      --timeout)
        SETUP_TIMEOUT="${2:?Faltou valor para --timeout}"
        shift 2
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

cleanup_tarefa2() {
  log_step "Removendo recursos do PostgreSQL no namespace '${NAMESPACE}'"
  kubectl delete -n "${NAMESPACE}" -f "${POSTGRES_DEPLOY_YAML}" --ignore-not-found
  kubectl delete -n "${NAMESPACE}" -f "${CONFIG_SECRET_YAML}" --ignore-not-found

  if [[ "${CLEANUP_ALL}" == "true" ]]; then
    log_step "Removendo driver de armazenamento (local-path-storage)"
    kubectl delete -k "${STORAGE_DIR}" --ignore-not-found
  fi

  log_ok "Limpeza da Tarefa 2 concluída."
}

ensure_namespace_exists() {
  if [[ "${NAMESPACE}" != "default" ]] && ! kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1; then
    log_info "Criando namespace '${NAMESPACE}'..."
    kubectl create namespace "${NAMESPACE}"
  fi
}

setup_storage_driver() {
  log_step "Configurando driver de armazenamento padrão do Talos (local-path-provisioner)"

  local ns_ok="false" deploy_ok="false" sc_ok="false"
  kubectl get namespace local-path-storage >/dev/null 2>&1 && ns_ok="true"
  kubectl get deployment local-path-provisioner -n local-path-storage >/dev/null 2>&1 && deploy_ok="true"
  kubectl get storageclass local-path >/dev/null 2>&1 && sc_ok="true"

  if [[ "${ns_ok}" == "true" && "${deploy_ok}" == "true" && "${sc_ok}" == "true" && "${FORCE_APPLY}" != "true" ]]; then
    log_ok "Driver 'local-path-provisioner' e StorageClass 'local-path' já existem. Pulando apply (use --force para reaplicar)."
  else
    log_info "Aplicando ${STORAGE_DIR}/kustomization.yaml..."
    kubectl apply -k "${STORAGE_DIR}"
  fi

  log_info "Aguardando local-path-provisioner ficar Ready..."
  kubectl rollout status deployment/local-path-provisioner -n local-path-storage --timeout="${SETUP_TIMEOUT}s"

  if ! kubectl get storageclass local-path >/dev/null 2>&1; then
    log_error "StorageClass 'local-path' não foi criada."
    exit 1
  fi

  log_ok "StorageClass 'local-path' ativa:"
  kubectl get storageclass local-path
}

setup_config_and_secret() {
  log_step "Aplicando ConfigMap e Secret do PostgreSQL (namespace: ${NAMESPACE})"

  local cm_ok="false" sec_ok="false"
  kubectl get configmap postgres-config -n "${NAMESPACE}" >/dev/null 2>&1 && cm_ok="true"
  kubectl get secret postgres-secret -n "${NAMESPACE}" >/dev/null 2>&1 && sec_ok="true"

  if [[ "${cm_ok}" == "true" && "${sec_ok}" == "true" && "${FORCE_APPLY}" != "true" ]]; then
    log_ok "ConfigMap 'postgres-config' e Secret 'postgres-secret' já existem. Pulando apply (use --force para reaplicar)."
  else
    log_info "Aplicando ${CONFIG_SECRET_YAML}..."
    kubectl apply -n "${NAMESPACE}" -f "${CONFIG_SECRET_YAML}"
    log_ok "ConfigMap 'postgres-config' e Secret 'postgres-secret' aplicados."
  fi
}

wait_for_pvc_bound() {
  local pvc_name="$1"
  local timeout="$2"
  local start_ts now elapsed phase
  start_ts=$(date +%s)

  log_info "Aguardando PVC '${pvc_name}' atingir status Bound (timeout: ${timeout}s)..."
  while true; do
    phase=$(kubectl get pvc "${pvc_name}" -n "${NAMESPACE}" -o jsonpath='{.status.phase}' 2>/dev/null || true)
    if [[ "${phase}" == "Bound" ]]; then
      local pv_name
      pv_name=$(kubectl get pvc "${pvc_name}" -n "${NAMESPACE}" -o jsonpath='{.spec.volumeName}' 2>/dev/null || true)
      log_ok "PVC '${pvc_name}' Bound ao PersistentVolume '${pv_name}'."
      return 0
    fi

    now=$(date +%s)
    elapsed=$((now - start_ts))
    if (( elapsed >= timeout )); then
      log_error "Timeout aguardando PVC '${pvc_name}' ficar Bound (status atual: ${phase:-desconhecido})."
      kubectl describe pvc "${pvc_name}" -n "${NAMESPACE}" || true
      return 1
    fi
    sleep 3
  done
}

wait_for_postgres_ready() {
  local pg_user="$1"
  local pg_db="$2"
  local timeout="$3"
  local start_ts now elapsed
  start_ts=$(date +%s)

  log_info "Aguardando PostgreSQL aceitar conexões (pg_isready -U ${pg_user} -d ${pg_db})..."
  while ! kubectl exec -n "${NAMESPACE}" deploy/postgres-db -- pg_isready -U "${pg_user}" -d "${pg_db}" >/dev/null 2>&1; do
    now=$(date +%s)
    elapsed=$((now - start_ts))
    if (( elapsed >= timeout )); then
      log_error "Timeout aguardando pg_isready no Pod postgres-db."
      return 1
    fi
    sleep 2
  done
  log_ok "PostgreSQL pronto e aceitando conexões."
}

setup_postgres_and_pvc() {
  log_step "Configurando PVC e Deployment do PostgreSQL (namespace: ${NAMESPACE})"

  local pvc_ok="false" deploy_ok="false"
  kubectl get pvc postgres-pvc -n "${NAMESPACE}" >/dev/null 2>&1 && pvc_ok="true"
  kubectl get deployment postgres-db -n "${NAMESPACE}" >/dev/null 2>&1 && deploy_ok="true"

  if [[ "${pvc_ok}" == "true" && "${deploy_ok}" == "true" && "${FORCE_APPLY}" != "true" ]]; then
    log_ok "PVC 'postgres-pvc' e Deployment 'postgres-db' já existem. Pulando apply (use --force para reaplicar)."
  else
    log_info "Aplicando ${POSTGRES_DEPLOY_YAML}..."
    kubectl apply -n "${NAMESPACE}" -f "${POSTGRES_DEPLOY_YAML}"
  fi

  wait_for_pvc_bound "postgres-pvc" "${SETUP_TIMEOUT}"

  log_info "Aguardando rollout do Deployment 'postgres-db'..."
  kubectl rollout status deployment/postgres-db -n "${NAMESPACE}" --timeout="${SETUP_TIMEOUT}s"

  local pg_user pg_db
  pg_user=$(kubectl get configmap postgres-config -n "${NAMESPACE}" -o jsonpath='{.data.POSTGRES_USER}' 2>/dev/null || true)
  pg_db=$(kubectl get configmap postgres-config -n "${NAMESPACE}" -o jsonpath='{.data.POSTGRES_DB}' 2>/dev/null || true)
  pg_user="${pg_user:-postgres}"
  pg_db="${pg_db:-sd_pratica}"

  wait_for_postgres_ready "${pg_user}" "${pg_db}" "${SETUP_TIMEOUT}"

  log_step "Verificando variáveis injetadas (ConfigMap + Secret) e recursos ativos"
  kubectl exec -n "${NAMESPACE}" deploy/postgres-db -- env | grep -E "^(POSTGRES_DB|POSTGRES_USER|PGDATA)=" || true
  echo ""
  kubectl get pvc,pv,pods -n "${NAMESPACE}" -o wide

  cat <<EOF

======================================================================
 Setup da Tarefa 2 concluído! (Cenário: ${MODE})
======================================================================
 Namespace:    ${NAMESPACE}
 StorageClass: local-path (local-path-storage)
 PVC / Deploy: postgres-pvc / postgres-db
 Banco / User: ${pg_db} / ${pg_user}

 Próximo passo — validar, popular SQL e testar persistência após deleção:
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
    cleanup_tarefa2
    exit 0
  fi

  ensure_namespace_exists
  setup_storage_driver
  setup_config_and_secret
  setup_postgres_and_pvc
}

main "$@"
