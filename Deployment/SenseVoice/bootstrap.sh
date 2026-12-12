#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
venv_dir="${SENSEVOICE_VENV_DIR:-${script_dir}/.venv}"

python3 -m venv --system-site-packages "${venv_dir}"
"${venv_dir}/bin/python" - <<'PY'
import torch

if not torch.cuda.is_available():
    raise SystemExit("CUDA-enabled PyTorch is required for SenseVoice on DGX Spark")

print(f"Using PyTorch {torch.__version__} with {torch.cuda.get_device_name(0)}")
PY

pip_args=(--prefer-binary --upgrade)
if [[ -n "${SENSEVOICE_PIP_INDEX_URL:-}" ]]; then
    pip_args+=(--index-url "${SENSEVOICE_PIP_INDEX_URL}")
fi

PIP_DISABLE_PIP_VERSION_CHECK=1 "${venv_dir}/bin/pip" install "${pip_args[@]}" funasr fastapi "uvicorn[standard]" python-multipart
"${venv_dir}/bin/funasr-server" --help >/dev/null

echo "SenseVoice runtime is ready in ${venv_dir}"
