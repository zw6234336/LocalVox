# Local Offline LLM on Mac (MLX / Qwen3-4B)

本目录用于在 Apple Silicon Mac 本机运行 `mlx-community/Qwen3-4B-Instruct-2507-4bit`，提供完全离线、OpenAI 兼容的 `/v1/chat/completions` 接口（端口 `8001`），供 `VoiceInput` 做实时同音字语义纠错与本地自进化学习提示。

## 安装与启动

```bash
chmod +x Deployment/LocalLLM/*.sh
./Deployment/LocalLLM/bootstrap.sh
./Deployment/LocalLLM/install-launchd.sh
```

## 常用管理命令

```bash
# 健康检查
curl -sf --noproxy '*' http://127.0.0.1:8001/health

# 查看日志
tail -f ~/Library/Logs/voiceinput-local-llm.log

# 重启服务
launchctl kickstart -k "gui/$(id -u)/com.zhangwei.voiceinput.local-llm"

# 卸载服务
./Deployment/LocalLLM/install-launchd.sh --uninstall
```
