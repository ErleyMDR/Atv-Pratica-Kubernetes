#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# tarefa2/exec_tarefa.sh — Tarefa 2: Validação, Carga SQL, Deleção do Pod e Persistência
#
# Responsabilidades:
#   1. Validar existência do local-path-storage, StorageClass, PVC/PV e postgres-db
#      (acionando ./setup_tarefa.sh automaticamente se faltar algum recurso)
#   2. Executar todos os scripts SQL em postgres/sql/ ordenadamente via psql
#   3. Coletar baseline pré-deleção (SQL hash, PVC/PV, talosctl containers/stats/ls)
#   4. Deletar o Pod do PostgreSQL e cronometrar término, recriação e pg_isready
#   5. Validar persistência integral dos dados após recriação e gerar resumo_metricas.md
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=../common.sh
source "${REPO_ROOT}/common.sh"

NAMESPACE="${NAMESPACE:-default}"
CHECK_ONLY="false"
NO_SETUP="false"
RESET_DB="false"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-180}"
OUT_DIR=""

SQL_DIR="${SCRIPT_DIR}/postgres/sql"

# Metadados capturados durante a execução
PG_USER="postgres"
PG_DB="sd_pratica"
PV_NAME=""
PV_PATH=""
PV_NODE=""
OLD_POD=""
OLD_UID=""
OLD_IP=""
OLD_NODE=""
OLD_NODE_IP=""
OLD_VM=""
NEW_POD=""
NEW_UID=""
NEW_IP=""
NEW_NODE=""
NEW_NODE_IP=""
NEW_VM=""

# Métricas cronometradas
POD_TERMINATE_SECONDS="N/A"
POD_RECREATE_SECONDS="N/A"
PG_READY_SECONDS="N/A"
PRE_HASH=""
POST_HASH=""
PERSISTENCE_OK="false"

usage() {
  cat <<EOF
Uso: $(basename "$0") [opções]

Valida a infraestrutura da Tarefa 2, executa os scripts SQL em postgres/sql/,
deleta o Pod do PostgreSQL coletando métricas e comprova a persistência dos dados.

Opções:
  -m, --mode <single|ha>  Cenário alvo (se omitido, detecta automaticamente)
  -n, --namespace <ns>    Namespace do PostgreSQL (padrão: default)
      --check             Apenas valida se local-path-storage, PV/PVC e postgres-db existem
      --no-setup          Não chama setup_tarefa.sh automaticamente caso falte algum recurso
      --reset-db          Recria as tabelas (DROP TABLE ... CASCADE) antes dos scripts SQL
      --timeout <seg>     Timeout para recriação do Pod e pg_isready (padrão: 180)
      --out-dir <dir>     Diretório de saída dos logs/relatório
  -h, --help              Exibe esta ajuda

Exemplos:
  ./$(basename "$0")
  ./$(basename "$0") --check
  ./$(basename "$0") --reset-db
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
      --check)
        CHECK_ONLY="true"
        shift
        ;;
      --no-setup)
        NO_SETUP="true"
        shift
        ;;
      --reset-db)
        RESET_DB="true"
        shift
        ;;
      --timeout)
        WAIT_TIMEOUT="${2:?Faltou valor para --timeout}"
        shift 2
        ;;
      --out-dir)
        OUT_DIR="${2:?Faltou caminho para --out-dir}"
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

# ------------------------------------------------------------------------------
# 1. Validação da existência de local-path-storage, PV/PVC e Postgres
# ------------------------------------------------------------------------------
MISSING_RESOURCES=()

validate_tarefa2_resources() {
  MISSING_RESOURCES=()
  log_step "Validando infraestrutura da Tarefa 2 (local-path-storage, PV/PVC e postgres-db)"

  # 1) Namespace + Deployment local-path-provisioner + StorageClass
  if kubectl get namespace local-path-storage >/dev/null 2>&1; then
    local prov_ready
    prov_ready=$(kubectl get deployment local-path-provisioner -n local-path-storage -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)
    if [[ "${prov_ready:-0}" -ge 1 ]]; then
      log_ok "local-path-storage: Deployment local-path-provisioner ativo (${prov_ready} Ready)."
    else
      log_warn "local-path-storage existe, mas local-path-provisioner não está Ready."
      MISSING_RESOURCES+=("local-path-provisioner(not-ready)")
    fi
  else
    log_warn "Namespace 'local-path-storage' não encontrado."
    MISSING_RESOURCES+=("local-path-storage")
  fi

  if kubectl get storageclass local-path >/dev/null 2>&1; then
    log_ok "StorageClass 'local-path' encontrada."
  else
    log_warn "StorageClass 'local-path' não encontrada."
    MISSING_RESOURCES+=("storageclass/local-path")
  fi

  # 2) ConfigMap e Secret
  if kubectl get configmap postgres-config -n "${NAMESPACE}" >/dev/null 2>&1 && \
     kubectl get secret postgres-secret -n "${NAMESPACE}" >/dev/null 2>&1; then
    log_ok "ConfigMap 'postgres-config' e Secret 'postgres-secret' encontrados."
  else
    log_warn "ConfigMap 'postgres-config' e/ou Secret 'postgres-secret' ausentes em '${NAMESPACE}'."
    MISSING_RESOURCES+=("postgres-config-secret")
  fi

  # 3) PVC e PersistentVolume
  if kubectl get pvc postgres-pvc -n "${NAMESPACE}" >/dev/null 2>&1; then
    local pvc_phase pv_name
    pvc_phase=$(kubectl get pvc postgres-pvc -n "${NAMESPACE}" -o jsonpath='{.status.phase}' 2>/dev/null || true)
    pv_name=$(kubectl get pvc postgres-pvc -n "${NAMESPACE}" -o jsonpath='{.spec.volumeName}' 2>/dev/null || true)

    if [[ "${pvc_phase}" == "Bound" && -n "${pv_name}" ]] && kubectl get pv "${pv_name}" >/dev/null 2>&1; then
      PV_NAME="${pv_name}"
      PV_PATH=$(kubectl get pv "${PV_NAME}" -o jsonpath='{.spec.local.path}{.spec.hostPath.path}' 2>/dev/null || true)
      PV_NODE=$(kubectl get pv "${PV_NAME}" -o jsonpath='{.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0]}' 2>/dev/null || true)
      log_ok "PVC 'postgres-pvc' Bound ao PersistentVolume '${PV_NAME}' (nó=${PV_NODE:-N/A}, path=${PV_PATH:-N/A})."
    else
      log_warn "PVC 'postgres-pvc' encontrado, mas ainda não Bound a um PersistentVolume (status=${pvc_phase:-desconhecido})."
      MISSING_RESOURCES+=("pv-bound")
    fi
  else
    log_warn "PVC 'postgres-pvc' não encontrado em '${NAMESPACE}'."
    MISSING_RESOURCES+=("pvc/postgres-pvc")
  fi

  # 4) Deployment postgres-db
  if kubectl get deployment postgres-db -n "${NAMESPACE}" >/dev/null 2>&1; then
    local pg_ready
    pg_ready=$(kubectl get deployment postgres-db -n "${NAMESPACE}" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)
    if [[ "${pg_ready:-0}" -ge 1 ]]; then
      log_ok "Deployment 'postgres-db' ativo (${pg_ready} Ready)."
    else
      log_warn "Deployment 'postgres-db' existe, mas ainda não está Ready."
      MISSING_RESOURCES+=("deployment/postgres-db(not-ready)")
    fi
  else
    log_warn "Deployment 'postgres-db' não encontrado em '${NAMESPACE}'."
    MISSING_RESOURCES+=("deployment/postgres-db")
  fi

  [[ ${#MISSING_RESOURCES[@]} -eq 0 ]]
}

ensure_resources_or_setup() {
  if validate_tarefa2_resources; then
    return 0
  fi

  if [[ "${CHECK_ONLY}" == "true" ]]; then
    log_warn "Validação incompleta. Ausentes/pendentes: ${MISSING_RESOURCES[*]}"
    exit 1
  fi

  if [[ "${NO_SETUP}" == "true" ]]; then
    log_error "Recursos ausentes ou não prontos (${MISSING_RESOURCES[*]}) e --no-setup foi informado."
    log_info "Execute primeiro: ${SCRIPT_DIR}/setup_tarefa.sh --mode ${MODE} --namespace ${NAMESPACE}"
    exit 1
  fi

  log_warn "Recursos ausentes/pendentes (${MISSING_RESOURCES[*]}). Acionando setup_tarefa.sh..."
  bash "${SCRIPT_DIR}/setup_tarefa.sh" --mode "${MODE}" --namespace "${NAMESPACE}"

  if ! validate_tarefa2_resources; then
    log_error "Mesmo após executar setup_tarefa.sh, ainda há pendências: ${MISSING_RESOURCES[*]}"
    exit 1
  fi
}

load_postgres_metadata() {
  local cfg_user cfg_db
  cfg_user=$(kubectl get configmap postgres-config -n "${NAMESPACE}" -o jsonpath='{.data.POSTGRES_USER}' 2>/dev/null || true)
  cfg_db=$(kubectl get configmap postgres-config -n "${NAMESPACE}" -o jsonpath='{.data.POSTGRES_DB}' 2>/dev/null || true)
  PG_USER="${cfg_user:-postgres}"
  PG_DB="${cfg_db:-sd_pratica}"

  log_info "Conexão configurada via ConfigMap: database='${PG_DB}', user='${PG_USER}'"
}

# ------------------------------------------------------------------------------
# 2. Execução dos scripts SQL em postgres/sql/
# ------------------------------------------------------------------------------
execute_sql_scripts() {
  log_step "Executando scripts SQL de ${SQL_DIR} no banco '${PG_DB}'"

  if [[ ! -d "${SQL_DIR}" ]]; then
    log_error "Diretório SQL não encontrado: ${SQL_DIR}"
    exit 1
  fi

  local sql_files=()
  while IFS= read -r file; do
    sql_files+=("${file}")
  done < <(find "${SQL_DIR}" -maxdepth 1 -type f -name '*.sql' | LC_ALL=C sort)

  if [[ ${#sql_files[@]} -eq 0 ]]; then
    log_error "Nenhum arquivo .sql encontrado em ${SQL_DIR}"
    exit 1
  fi

  local sql_log="${OUT_DIR}/01_pre_delecao/sql_exec.log"
  : > "${sql_log}"

  if [[ "${RESET_DB}" == "true" ]]; then
    log_warn "Flag --reset-db ativa: recriando tabelas antes de executar os scripts SQL..."
    {
      echo "=== RESET DB: DROP TABLE IF EXISTS tarefa, trabalho, cadeira CASCADE ==="
      kubectl exec -i -n "${NAMESPACE}" deploy/postgres-db -- \
        psql -U "${PG_USER}" -d "${PG_DB}" -v ON_ERROR_STOP=1 \
        -c "DROP TABLE IF EXISTS tarefa, trabalho, cadeira CASCADE;"
      echo ""
    } >> "${sql_log}" 2>&1
  fi

  local sql_file base
  for sql_file in "${sql_files[@]}"; do
    base=$(basename "${sql_file}")
    log_info "Executando ${base}..."
    {
      echo "=== ${base} ($(date -Is)) ==="
      kubectl exec -i -n "${NAMESPACE}" deploy/postgres-db -- \
        psql -U "${PG_USER}" -d "${PG_DB}" -v ON_ERROR_STOP=1 < "${sql_file}"
      echo ""
    } >> "${sql_log}" 2>&1
    log_ok "${base} executado com sucesso."
  done
}

# Captura snapshot determinístico dos dados e gera hash SHA-256
capture_sql_snapshot() {
  local snapshot_file="$1"
  local hash_file="$2"

  kubectl exec -i -n "${NAMESPACE}" deploy/postgres-db -- \
    psql -U "${PG_USER}" -d "${PG_DB}" -v ON_ERROR_STOP=1 -X -P pager=off <<'EOSQL' > "${snapshot_file}"
\echo '=== Contagem de registros ==='
SELECT 'cadeira' AS tabela, COUNT(*) AS total FROM cadeira
UNION ALL
SELECT 'trabalho' AS tabela, COUNT(*) AS total FROM trabalho
UNION ALL
SELECT 'tarefa' AS tabela, COUNT(*) AS total FROM tarefa
ORDER BY tabela;

\echo ''
\echo '=== Cadeira ==='
SELECT id, nome, sigla, semestre, ativa FROM cadeira ORDER BY id;

\echo ''
\echo '=== Trabalho (incluindo data_entrega) ==='
SELECT id, nome, tipo, data_entrega, cadeira_id FROM trabalho ORDER BY id;

\echo ''
\echo '=== Tarefas ==='
SELECT t.numero, t.concluida, LEFT(t.descricao, 70) AS resumo, tr.data_entrega, c.sigla
FROM tarefa t
JOIN trabalho tr ON tr.id = t.trabalho_id
JOIN cadeira c ON c.id = tr.cadeira_id
ORDER BY t.numero;
EOSQL

  # Hash sobre consulta determinística sem timestamps voláteis
  kubectl exec -i -n "${NAMESPACE}" deploy/postgres-db -- \
    psql -U "${PG_USER}" -d "${PG_DB}" -v ON_ERROR_STOP=1 -X -At -F '|' <<'EOSQL' | sha256sum | awk '{print $1}' > "${hash_file}"
SELECT 'C', id, nome, sigla, semestre, ativa FROM cadeira ORDER BY id;
SELECT 'W', id, nome, COALESCE(tipo,''), COALESCE(descricao,''), cadeira_id, data_entrega FROM trabalho ORDER BY id;
SELECT 'T', id, numero, COALESCE(descricao,''), trabalho_id, concluida FROM tarefa ORDER BY numero, id;
EOSQL
}

# ------------------------------------------------------------------------------
# Coleta de métricas do Talos Linux no nó do Pod
# ------------------------------------------------------------------------------
collect_talos_metrics_for_node() {
  local node_ip="$1"
  local dest_dir="$2"
  local include_logs="${3:-false}"

  if [[ -z "${node_ip}" ]]; then
    return 0
  fi

  {
    echo "=== talosctl containers --namespace cri (${node_ip}) — $(date -Is) ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" containers --namespace cri 2>&1 || true
  } > "${dest_dir}/talos_containers_cri.log"

  {
    echo "=== talosctl stats --namespace cri (${node_ip}) — $(date -Is) ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" stats --namespace cri 2>&1 || true
  } > "${dest_dir}/talos_stats_cri.log"

  {
    echo "=== talosctl service (${node_ip}) — $(date -Is) ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" service 2>&1 || true
    echo ""
    echo "=== talosctl service kubelet ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" service kubelet 2>&1 || true
    echo ""
    echo "=== talosctl service cri ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" service cri 2>&1 || true
  } > "${dest_dir}/talos_service.log"

  {
    echo "=== talosctl ls /var/local-path-provisioner (${node_ip}) — $(date -Is) ==="
    talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" ls /var/local-path-provisioner 2>&1 || true
    if [[ -n "${PV_PATH}" ]]; then
      echo ""
      echo "=== talosctl ls ${PV_PATH} ==="
      talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" ls "${PV_PATH}" 2>&1 || true
      echo ""
      echo "=== talosctl ls ${PV_PATH}/pgdata ==="
      talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" ls "${PV_PATH}/pgdata" 2>&1 || true
    fi
  } > "${dest_dir}/talos_storage_ls.log"

  if [[ "${include_logs}" == "true" ]]; then
    {
      echo "=== talosctl logs kubelet --tail 150 (${node_ip}) — $(date -Is) ==="
      talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" logs kubelet --tail 150 2>&1 || true
    } > "${dest_dir}/talos_logs_kubelet.log"

    {
      echo "=== talosctl logs cri --tail 150 (${node_ip}) — $(date -Is) ==="
      talosctl --talosconfig "${TALOSCONFIG_PATH}" --endpoints "${node_ip}" --nodes "${node_ip}" logs cri --tail 150 2>&1 || true
    } > "${dest_dir}/talos_logs_cri.log"
  fi
}

collect_k8s_resources_snapshot() {
  local dest_file="$1"
  {
    echo "=== kubectl get storageclass,pvc,pv,deployment,pods -o wide — $(date -Is) ==="
    kubectl get storageclass 2>&1 || true
    echo ""
    kubectl get pvc,pv,deployment,pods -n "${NAMESPACE}" -o wide 2>&1 || true
    echo ""
    echo "=== kubectl describe pvc postgres-pvc ==="
    kubectl describe pvc postgres-pvc -n "${NAMESPACE}" 2>&1 || true
    echo ""
    if [[ -n "${PV_NAME}" ]]; then
      echo "=== kubectl describe pv ${PV_NAME} ==="
      kubectl describe pv "${PV_NAME}" 2>&1 || true
      echo ""
    fi
    echo "=== Variáveis injetadas no Pod (ConfigMap + Secret) ==="
    kubectl exec -n "${NAMESPACE}" deploy/postgres-db -- env 2>&1 | grep -E "^(POSTGRES_DB|POSTGRES_USER|PGDATA)=" || true
  } > "${dest_file}"
}

# ------------------------------------------------------------------------------
# 3. Baseline pré-deleção
# ------------------------------------------------------------------------------
collect_pre_deletion_baseline() {
  log_step "Coletando baseline pré-deleção em ${OUT_DIR}/01_pre_delecao"

  OLD_POD=$(kubectl get pods -n "${NAMESPACE}" -l app=postgres-db --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}')
  OLD_UID=$(kubectl get pod "${OLD_POD}" -n "${NAMESPACE}" -o jsonpath='{.metadata.uid}')
  OLD_IP=$(kubectl get pod "${OLD_POD}" -n "${NAMESPACE}" -o jsonpath='{.status.podIP}')
  OLD_NODE=$(kubectl get pod "${OLD_POD}" -n "${NAMESPACE}" -o jsonpath='{.spec.nodeName}')
  OLD_NODE_IP=$(get_ip_by_k8s_node "${OLD_NODE}")
  OLD_VM=$(get_vm_for_ip "${OLD_NODE_IP}" || echo "desconhecida")

  collect_k8s_resources_snapshot "${OUT_DIR}/01_pre_delecao/k8s_resources.log"
  capture_sql_snapshot "${OUT_DIR}/01_pre_delecao/sql_snapshot.log" "${OUT_DIR}/01_pre_delecao/sql_hash.txt"
  PRE_HASH=$(cat "${OUT_DIR}/01_pre_delecao/sql_hash.txt")

  collect_talos_metrics_for_node "${OLD_NODE_IP}" "${OUT_DIR}/01_pre_delecao" "false"

  log_ok "Baseline salvo: Pod=${OLD_POD} (UID=${OLD_UID}, Node=${OLD_NODE}/${OLD_VM}, SHA-256=${PRE_HASH:0:12}...)"
}

# ------------------------------------------------------------------------------
# 4. Deleção do Pod + acompanhamento e cronometragem até recriação
# ------------------------------------------------------------------------------
delete_pod_and_watch_recreation() {
  log_step "Simulando exclusão do Pod '${OLD_POD}' e cronometrando recriação automática"

  local t0 now elapsed terminated_ts=0 recreated_ts=0 last_log=0
  t0=$(date +%s)

  kubectl delete pod "${OLD_POD}" -n "${NAMESPACE}" --wait=false

  while true; do
    now=$(date +%s)
    elapsed=$((now - t0))

    if (( terminated_ts == 0 )); then
      if ! kubectl get pod "${OLD_POD}" -n "${NAMESPACE}" >/dev/null 2>&1; then
        terminated_ts=${now}
        POD_TERMINATE_SECONDS=$((terminated_ts - t0))
        log_ok "Pod antigo '${OLD_POD}' encerrado em ${POD_TERMINATE_SECONDS}s."
      fi
    fi

    # Busca novo Pod diferente de OLD_POD em estado 1/1 Running
    local candidate
    candidate=$(kubectl get pods -n "${NAMESPACE}" -l app=postgres-db --no-headers 2>/dev/null \
      | awk -v old="${OLD_POD}" '$1 != old && $3 == "Running" {split($2,a,"/"); if (a[1]==a[2] && a[1]>0) {print $1; exit}}' || true)

    if [[ -n "${candidate}" ]]; then
      NEW_POD="${candidate}"
      recreated_ts=${now}
      POD_RECREATE_SECONDS=$((recreated_ts - t0))
      log_ok "Novo Pod '${NEW_POD}' criado e 1/1 Running em ${POD_RECREATE_SECONDS}s."
      break
    fi

    if (( elapsed >= WAIT_TIMEOUT )); then
      log_error "Timeout (${WAIT_TIMEOUT}s) aguardando recriação do Pod do PostgreSQL."
      kubectl get pods -n "${NAMESPACE}" -l app=postgres-db -o wide || true
      exit 1
    fi

    if (( elapsed - last_log >= 10 )); then
      log_info "Aguardando recriação do Pod... (${elapsed}s/${WAIT_TIMEOUT}s)"
      last_log=${elapsed}
    fi
    sleep 1
  done

  # Se OLD_POD ainda estava em Terminating quando NEW_POD já subiu, registra o término depois ou marca <= POD_RECREATE_SECONDS
  if (( terminated_ts == 0 )); then
    POD_TERMINATE_SECONDS="<=${POD_RECREATE_SECONDS}"
  fi

  log_info "Aguardando PostgreSQL aceitar conexões no novo Pod '${NEW_POD}'..."
  while ! kubectl exec -n "${NAMESPACE}" "pod/${NEW_POD}" -- pg_isready -U "${PG_USER}" -d "${PG_DB}" >/dev/null 2>&1; do
    now=$(date +%s)
    if (( now - t0 >= WAIT_TIMEOUT )); then
      log_error "Timeout aguardando pg_isready no novo Pod '${NEW_POD}'."
      exit 1
    fi
    sleep 1
  done
  PG_READY_SECONDS=$(( $(date +%s) - t0 ))
  log_ok "PostgreSQL pronto para conexões no novo Pod em ${PG_READY_SECONDS}s (total desde delete)."

  {
    echo "=== Transição pós-deleção — $(date -Is) ==="
    echo "Pod antigo: ${OLD_POD} (término: ${POD_TERMINATE_SECONDS}s)"
    echo "Pod novo:   ${NEW_POD} (1/1 Running: ${POD_RECREATE_SECONDS}s | pg_isready: ${PG_READY_SECONDS}s)"
    echo ""
    kubectl get pvc,pv,pods -n "${NAMESPACE}" -o wide 2>&1 || true
  } > "${OUT_DIR}/02_pos_delecao/k8s_pods_pvc.log"

  {
    echo "=== kubectl get events -n ${NAMESPACE} --sort-by=.lastTimestamp ==="
    kubectl get events -n "${NAMESPACE}" --sort-by=.lastTimestamp 2>&1 || true
  } > "${OUT_DIR}/02_pos_delecao/k8s_events.log"
}

# ------------------------------------------------------------------------------
# 5. Validação de persistência e coleta pós-recriação
# ------------------------------------------------------------------------------
validate_persistence_and_collect_post() {
  log_step "Validando persistência dos dados e coletando métricas pós-recriação"

  NEW_UID=$(kubectl get pod "${NEW_POD}" -n "${NAMESPACE}" -o jsonpath='{.metadata.uid}')
  NEW_IP=$(kubectl get pod "${NEW_POD}" -n "${NAMESPACE}" -o jsonpath='{.status.podIP}')
  NEW_NODE=$(kubectl get pod "${NEW_POD}" -n "${NAMESPACE}" -o jsonpath='{.spec.nodeName}')
  NEW_NODE_IP=$(get_ip_by_k8s_node "${NEW_NODE}")
  NEW_VM=$(get_vm_for_ip "${NEW_NODE_IP}" || echo "desconhecida")

  collect_k8s_resources_snapshot "${OUT_DIR}/03_pos_recriacao/k8s_resources.log"
  capture_sql_snapshot "${OUT_DIR}/03_pos_recriacao/sql_snapshot.log" "${OUT_DIR}/03_pos_recriacao/sql_hash.txt"
  POST_HASH=$(cat "${OUT_DIR}/03_pos_recriacao/sql_hash.txt")

  collect_talos_metrics_for_node "${NEW_NODE_IP}" "${OUT_DIR}/03_pos_recriacao" "true"

  {
    echo "=== kubectl get events -n ${NAMESPACE} --sort-by=.lastTimestamp ==="
    kubectl get events -n "${NAMESPACE}" --sort-by=.lastTimestamp 2>&1 || true
  } > "${OUT_DIR}/03_pos_recriacao/k8s_events.log"

  if [[ "${PRE_HASH}" == "${POST_HASH}" && -n "${PRE_HASH}" ]]; then
    PERSISTENCE_OK="true"
    log_ok "PERSISTÊNCIA VALIDADA! Hash SHA-256 idêntico antes e depois da deleção (${POST_HASH})."
  else
    PERSISTENCE_OK="false"
    log_error "DIVERGÊNCIA DETECTADA nos dados após recriação!"
    log_error "  Pré-deleção:  ${PRE_HASH}"
    log_error "  Pós-deleção:  ${POST_HASH}"
    exit 1
  fi
}

# ------------------------------------------------------------------------------
# 6. Relatório consolidado em Markdown (resumo_metricas.md)
# ------------------------------------------------------------------------------
generate_markdown_report() {
  log_step "Gerando relatório consolidado em Markdown (${OUT_DIR}/resumo_metricas.md)"

  local report_file="${OUT_DIR}/resumo_metricas.md"
  local pre_cri post_cri pre_stats post_stats sql_snap storage_ls

  pre_cri=$(grep -E "NAMESPACE|postgres" "${OUT_DIR}/01_pre_delecao/talos_containers_cri.log" 2>/dev/null || true)
  post_cri=$(grep -E "NAMESPACE|postgres" "${OUT_DIR}/03_pos_recriacao/talos_containers_cri.log" 2>/dev/null || true)
  pre_stats=$(grep -E "NAMESPACE|postgres" "${OUT_DIR}/01_pre_delecao/talos_stats_cri.log" 2>/dev/null || true)
  post_stats=$(grep -E "NAMESPACE|postgres" "${OUT_DIR}/03_pos_recriacao/talos_stats_cri.log" 2>/dev/null || true)
  sql_snap=$(cat "${OUT_DIR}/03_pos_recriacao/sql_snapshot.log" 2>/dev/null || true)
  storage_ls=$(cat "${OUT_DIR}/03_pos_recriacao/talos_storage_ls.log" 2>/dev/null || true)

  cat > "${report_file}" <<EOF
# Relatório da Tarefa 2 — Configurações, Segredos e Persistência de Dados

- **Data da execução:** $(date -Is)
- **Cenário validado:** \`${MODE}\` (\`${CLUSTER_NAME}\`)
- **Namespace / Banco:** \`${NAMESPACE}\` · \`${PG_DB}\` (usuário \`${PG_USER}\`)
- **StorageClass / PVC / PV:** \`local-path\` · \`postgres-pvc\` · \`${PV_NAME}\`
- **Caminho persistente na VM:** \`${PV_PATH:-N/A}\` (nó com \`nodeAffinity\`: \`${PV_NODE:-N/A}\`)
- **Diretório de evidências:** \`${OUT_DIR}\`

---

## 1. Ciclo de Vida do Pod (Antes vs Depois da Deleção)

| Atributo | Pod Antigo (Pré-deleção) | Pod Recriado (Pós-deleção) |
|---|---|---|
| **Nome do Pod** | \`${OLD_POD}\` | \`${NEW_POD}\` |
| **UID** | \`${OLD_UID}\` | \`${NEW_UID}\` |
| **IP do Pod** | \`${OLD_IP}\` | \`${NEW_IP}\` |
| **Nó Kubernetes** | \`${OLD_NODE}\` | \`${NEW_NODE}\` |
| **VM VirtualBox / IP** | \`${OLD_VM}\` (\`${OLD_NODE_IP}\`) | \`${NEW_VM}\` (\`${NEW_NODE_IP}\`) |

> **Observação de arquitetura:** Mesmo após a exclusão do Pod, o novo Pod foi reagendado no **mesmo nó** (\`${NEW_NODE}\`) devido à \`nodeAffinity\` definida pelo \`local-path-provisioner\` no \`PersistentVolume\`, garantindo acesso ao diretório persistente gravado na VM.

---

## 2. Métricas Cronometradas na Recriação do Pod

| Métrica | Valor Medido | Significado |
|---|---:|---|
| **Término do Pod antigo** (\`kubectl delete pod\`) | \`${POD_TERMINATE_SECONDS}s\` | Encerramento gracioso do PostgreSQL (SIGTERM + desmontagem segura do volume). |
| **Recriação até \`1/1 Running\`** | \`${POD_RECREATE_SECONDS}s\` | Reconciliação pelo \`ReplicaSetController\`, vinculação do mesmo PVC/PV e subida do contêiner. |
| **Disponibilidade do banco (\`pg_isready\`)** | \`${PG_READY_SECONDS}s\` | Tempo total desde o \`delete pod\` até o PostgreSQL aceitar conexões novamente. |

---

## 3. Validação de Persistência dos Dados (SQL + SHA-256)

| Verificação | Resultado |
|---|---|
| **SHA-256 pré-deleção** | \`${PRE_HASH}\` |
| **SHA-256 pós-recriação** | \`${POST_HASH}\` |
| **Integridade dos dados** | **$( [[ "${PERSISTENCE_OK}" == "true" ]] && echo "VALIDADA (100% íntegra)" || echo "FALHOU" )** |

\`\`\`text
${sql_snap}
\`\`\`

---

## 4. Contêineres e Métricas Talos (\`talosctl containers\` e \`talosctl stats\`)

### Contêiner PostgreSQL (\`--namespace cri\`) — Pré-deleção
\`\`\`text
${pre_cri:-(sem dados)}
\`\`\`

### Contêiner PostgreSQL (\`--namespace cri\`) — Pós-recriação
\`\`\`text
${post_cri:-(sem dados)}
\`\`\`

### Consumo de CPU e Memória (\`talosctl stats --namespace cri\`) — Pré vs Pós
\`\`\`text
# Pré-deleção:
${pre_stats:-(sem dados)}

# Pós-recriação:
${post_stats:-(sem dados)}
\`\`\`

---

## 5. Persistência Física na VM (\`talosctl ls\`)

\`\`\`text
${storage_ls:-(sem dados)}
\`\`\`

---

## 6. Arquivos de Evidências Gerados

- \`01_pre_delecao/\`: \`sql_exec.log\`, \`sql_snapshot.log\`, \`sql_hash.txt\`, \`k8s_resources.log\`, \`talos_containers_cri.log\`, \`talos_stats_cri.log\`, \`talos_service.log\`, \`talos_storage_ls.log\`
- \`02_pos_delecao/\`: \`k8s_pods_pvc.log\`, \`k8s_events.log\`
- \`03_pos_recriacao/\`: \`sql_snapshot.log\`, \`sql_hash.txt\`, \`k8s_resources.log\`, \`k8s_events.log\`, \`talos_containers_cri.log\`, \`talos_stats_cri.log\`, \`talos_service.log\`, \`talos_storage_ls.log\`, \`talos_logs_kubelet.log\`, \`talos_logs_cri.log\`
EOF

  log_ok "Relatório gerado: ${report_file}"
}

main() {
  parse_args "$@"
  check_prerequisites
  detect_or_validate_scenario
  ensure_cluster_accessible
  ensure_resources_or_setup

  if [[ "${CHECK_ONLY}" == "true" ]]; then
    log_ok "Todos os pré-requisitos da Tarefa 2 estão ativos e operacionais."
    exit 0
  fi

  load_postgres_metadata

  if [[ -z "${OUT_DIR}" ]]; then
    OUT_DIR="${SCRIPT_DIR}/logs/${MODE}-$(date +%Y%m%d-%H%M%S)"
  fi
  mkdir -p "${OUT_DIR}/01_pre_delecao" "${OUT_DIR}/02_pos_delecao" "${OUT_DIR}/03_pos_recriacao"

  execute_sql_scripts
  collect_pre_deletion_baseline
  delete_pod_and_watch_recreation
  validate_persistence_and_collect_post
  generate_markdown_report

  cat <<EOF

======================================================================
 Execução da Tarefa 2 concluída! (Cenário: ${MODE})
======================================================================
 Pod antigo -> novo: ${OLD_POD} -> ${NEW_POD}
 Nó / VM do volume:  ${NEW_NODE} / ${NEW_VM} (${NEW_NODE_IP})
 Persistência:       VALIDADA (SHA-256 idêntico: ${POST_HASH:0:16}...)
 Relatório Markdown: ${OUT_DIR}/resumo_metricas.md
 Logs detalhados:    ${OUT_DIR}/
======================================================================
EOF
}

main "$@"
