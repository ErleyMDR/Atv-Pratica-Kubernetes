#!/usr/bin/env bash
# ==============================================================================
# Biblioteca compartilhada dos scripts da Tarefa 1
# Reutiliza common.sh da raiz do repositório para mapear cenários (single / ha)
# ==============================================================================

TAREFA1_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${TAREFA1_DIR}/.." && pwd)"

# shellcheck source=../common.sh
source "${REPO_ROOT}/common.sh"
