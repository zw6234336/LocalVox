#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
venv_dir="${SENSEVOICE_VENV_DIR:-${script_dir}/.venv}"

if [[ ! -x "${venv_dir}/bin/funasr-server" ]]; then
    echo "SenseVoice is not installed. Run bootstrap.sh first." >&2
    exit 1
fi

exec "${venv_dir}/bin/funasr-server" \
    --model "${SENSEVOICE_MODEL:-sensevoice}" \
    --device "${SENSEVOICE_DEVICE:-cuda}" \
    --host "${SENSEVOICE_HOST:-0.0.0.0}" \
    --port "${SENSEVOICE_PORT:-8000}"
