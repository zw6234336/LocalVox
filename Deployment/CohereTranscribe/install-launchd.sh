#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
label="com.zhangwei.voiceinput.cohere-transcribe"
plist_dir="${HOME}/Library/LaunchAgents"
plist_path="${plist_dir}/${label}.plist"
log_dir="${HOME}/Library/Logs"
log_path="${log_dir}/voiceinput-cohere-transcribe.log"
template_path="${script_dir}/${label}.plist.template"
run_script="${script_dir}/run-cohere-transcribe.sh"
domain="gui/$(id -u)"

if [[ "${1:-}" == "--uninstall" ]]; then
    launchctl bootout "${domain}" "${plist_path}" 2>/dev/null || true
    rm -f "${plist_path}"
    echo "Uninstalled ${label}"
    exit 0
fi

if [[ ! -x "${run_script}" ]]; then
    chmod +x "${run_script}"
fi

mkdir -p "${plist_dir}" "${log_dir}"

python3 - "${template_path}" "${plist_path}" "${run_script}" "${script_dir}" "${log_path}" <<'PY'
import sys
from pathlib import Path

template_path, plist_path, run_script, workdir, log_path = sys.argv[1:6]
content = Path(template_path).read_text(encoding="utf-8")
content = (
    content.replace("__RUN_SCRIPT__", run_script)
    .replace("__WORKDIR__", workdir)
    .replace("__LOG_PATH__", log_path)
)
Path(plist_path).write_text(content, encoding="utf-8")
PY

launchctl bootout "${domain}" "${plist_path}" 2>/dev/null || true
launchctl bootstrap "${domain}" "${plist_path}"
echo "Installed and started ${label}"
echo "Plist: ${plist_path}"
echo "Logs:  ${log_path}"
