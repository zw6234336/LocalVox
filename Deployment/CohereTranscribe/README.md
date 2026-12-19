# Cohere Transcribe 2.0 on Local Mac (MLX)

本目录用于在 Apple Silicon Mac 本机运行 `CohereLabs/cohere-transcribe-2.0`（2B 参数，4.32 GB 原精度权重），提供完全离线、OpenAI 兼容的 `/v1/audio/transcriptions` 接口供 VoiceInput 调用。

## 安装与下载权重

在仓库根目录执行：

```bash
chmod +x Deployment/CohereTranscribe/*.sh
./Deployment/CohereTranscribe/bootstrap.sh
```

脚本会创建独立虚拟环境 `Deployment/CohereTranscribe/.venv`，安装 `mlx-audio` 与 FastAPI 服务依赖，并将 `CohereLabs/cohere-transcribe-2.0` 原权重缓存到本机 `~/.cache/huggingface/hub/`。

## 启动与后台常驻（launchd）

安装并启动开机自启后台服务（监听 `127.0.0.1:8000`，默认强制离线 `HF_HUB_OFFLINE=1`）：

```bash
./Deployment/CohereTranscribe/install-launchd.sh
```

常用管理命令：

```bash
# 查看日志
tail -f ~/Library/Logs/voiceinput-cohere-transcribe.log

# 重启服务
launchctl kickstart -k "gui/$(id -u)/com.zhangwei.voiceinput.cohere-transcribe"

# 卸载服务
./Deployment/CohereTranscribe/install-launchd.sh --uninstall
```

如需手动前台调试运行：

```bash
./Deployment/CohereTranscribe/run-cohere-transcribe.sh
```

## 环境变量说明

- `COHERE_TRANSCRIBE_MODEL`：默认 `CohereLabs/cohere-transcribe-2.0`
- `COHERE_TRANSCRIBE_BACKEND`：默认 `mlx`（可选 `transformers` 作为 PyTorch MPS/CPU 回退）
- `COHERE_TRANSCRIBE_LANGUAGE`：默认 `auto`（支持 14 种语言自动检测，含 `zh`、`en`、`ja`、`ko` 等）
- `COHERE_TRANSCRIBE_MODE`：默认 `clean`（可选 `verbatim` 保留口头语/重复）
- `COHERE_TRANSCRIBE_CODE_SWITCH_AUTO_MIN_SECONDS`：默认 `4.0`（请求 `zh` 且音频时长 ≥ 该阈值时自动切换为 `auto` 以提升中英混说准确率；设为 `0` 关闭）
- `COHERE_TRANSCRIBE_HOTWORD_BIAS`：默认 `1`（启用基于 `prompt` 热词的选择性 Trie-Beam 偏置解码；设为 `0` 关闭）
- `COHERE_TRANSCRIBE_OFFLINE`：默认 `1`（启用 `HF_HUB_OFFLINE=1` 与 `TRANSFORMERS_OFFLINE=1`）
- `COHERE_TRANSCRIBE_HOST` / `COHERE_TRANSCRIBE_PORT`：默认 `127.0.0.1` / `8000`

## 接口验证

```bash
# 健康检查
curl -sf http://127.0.0.1:8000/health

# 模拟 VoiceInput「测试连接」（缺 file 参数返回 422）
curl -i -X POST http://127.0.0.1:8000/v1/audio/transcriptions \
  -F model=CohereLabs/cohere-transcribe-2.0

# 语音转写测试
curl -X POST http://127.0.0.1:8000/v1/audio/transcriptions \
  -F model=CohereLabs/cohere-transcribe-2.0 \
  -F file=@/path/to/audio.wav
```

## VoiceInput 设置

1. 打开 VoiceInput「设置」，在 **语音识别 (ASR)** 中选择 **`Cohere Transcribe 2.0（本机）`**：
   - API URL：`http://127.0.0.1:8000/v1/audio/transcriptions`
   - API Key：留空
   - 模型：`CohereLabs/cohere-transcribe-2.0`
2. 点击「测试连接」并保存设置。
3. 在菜单栏「识别策略」中选择 **`云端优先`**（这里的“云端”即指向本机 `127.0.0.1:8000`），如需彻底零系统语音调用，可勾选 **`自托管/云端优先时跳过 Apple 语音（零系统语音调用）`**。
