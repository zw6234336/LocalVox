#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
venv_dir="${LOCAL_LLM_VENV_DIR:-${script_dir}/.venv}"
model_id="${LOCAL_LLM_MODEL:-mlx-community/Qwen3-4B-Instruct-2507-4bit}"

uv_bin=""
if command -v uv >/dev/null 2>&1; then
    uv_bin="$(command -v uv)"
elif [[ -x "${HOME}/.local/bin/uv" ]]; then
    uv_bin="${HOME}/.local/bin/uv"
fi

if [[ -n "${uv_bin}" ]]; then
    "${uv_bin}" venv --allow-existing --python 3.12 "${venv_dir}"
    "${uv_bin}" pip install --python "${venv_dir}/bin/python" --upgrade \
        "mlx-lm" \
        fastapi \
        "uvicorn[standard]" \
        huggingface_hub
else
    python3 -m venv "${venv_dir}"
    PIP_DISABLE_PIP_VERSION_CHECK=1 "${venv_dir}/bin/pip" install --upgrade \
        "mlx-lm" \
        fastapi \
        "uvicorn[standard]" \
        huggingface_hub
fi

"${venv_dir}/bin/python" - <<'PY'
import mlx_lm
print("Verified mlx_lm import:", mlx_lm.__name__)
PY

export HF_HUB_DISABLE_XET="${HF_HUB_DISABLE_XET:-1}"
if [[ -z "${HTTPS_PROXY:-}${https_proxy:-}" ]] && command -v scutil >/dev/null 2>&1; then
    proxy_host="$(scutil --proxy | awk '/HTTPSProxy/ {print $3; exit}')"
    proxy_port="$(scutil --proxy | awk '/HTTPSPort/ {print $3; exit}')"
    proxy_enabled="$(scutil --proxy | awk '/HTTPSEnable/ {print $3; exit}')"
    if [[ "${proxy_enabled}" == "1" && -n "${proxy_host}" && -n "${proxy_port}" ]]; then
        export HTTP_PROXY="http://${proxy_host}:${proxy_port}"
        export HTTPS_PROXY="http://${proxy_host}:${proxy_port}"
        export http_proxy="${HTTP_PROXY}"
        export https_proxy="${HTTPS_PROXY}"
    fi
fi

"${venv_dir}/bin/python" - "${model_id}" <<'PY'
import sys
import time
from huggingface_hub import snapshot_download

model_id = sys.argv[1]
try:
    cache_path = snapshot_download(repo_id=model_id, local_files_only=True)
    print(f"Found local cached {model_id} at: {cache_path}")
    raise SystemExit(0)
except Exception:
    pass

last_err = None
for attempt in range(1, 6):
    try:
        cache_path = snapshot_download(repo_id=model_id)
        print(f"Downloaded {model_id} to: {cache_path}")
        break
    except Exception as exc:
        last_err = exc
        print(f"Attempt {attempt}/5 failed: {exc}", file=sys.stderr)
        if attempt < 5:
            time.sleep(5)
else:
    raise SystemExit(last_err)
PY

echo "Local LLM runtime and model are ready in ${venv_dir}"
