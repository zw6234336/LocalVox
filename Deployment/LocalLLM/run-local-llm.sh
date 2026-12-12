#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
venv_dir="${LOCAL_LLM_VENV_DIR:-${script_dir}/.venv}"

export PATH="/opt/homebrew/bin:${HOME}/miniconda3/bin:${HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin:${PATH:-}"

if [[ ! -x "${venv_dir}/bin/uvicorn" ]]; then
    echo "Local LLM runtime is not installed. Run bootstrap.sh first." >&2
    exit 1
fi

if [[ "${LOCAL_LLM_OFFLINE:-1}" == "1" ]]; then
    export HF_HUB_OFFLINE=1
    export TRANSFORMERS_OFFLINE=1
fi

exec "${venv_dir}/bin/uvicorn" server:app \
    --app-dir "${script_dir}" \
    --host "${LOCAL_LLM_HOST:-127.0.0.1}" \
    --port "${LOCAL_LLM_PORT:-8001}" \
    --log-level info
