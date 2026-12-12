#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
venv_dir="${COHERE_TRANSCRIBE_VENV_DIR:-${script_dir}/.venv}"

export PATH="/opt/homebrew/bin:${HOME}/miniconda3/bin:${HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin:${PATH:-}"

if [[ ! -x "${venv_dir}/bin/uvicorn" ]]; then
    echo "Cohere Transcribe runtime is not installed. Run bootstrap.sh first." >&2
    exit 1
fi

if [[ "${COHERE_TRANSCRIBE_OFFLINE:-1}" == "1" ]]; then
    export HF_HUB_OFFLINE=1
    export TRANSFORMERS_OFFLINE=1
fi

exec "${venv_dir}/bin/uvicorn" server:app \
    --app-dir "${script_dir}" \
    --host "${COHERE_TRANSCRIBE_HOST:-127.0.0.1}" \
    --port "${COHERE_TRANSCRIBE_PORT:-8000}" \
    --log-level info
