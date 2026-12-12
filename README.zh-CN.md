# LocalVox

[English](README.md) | **简体中文** | [日本語](README.ja.md) | [한국어](README.ko.md)

**Local-first, privacy-preserving macOS voice input that rivals cloud dictation — running offline on your Mac.**

LocalVox 是一个原生 macOS 菜单栏语音输入应用（Swift / AppKit）。随着端侧语音与语言模型能力持续进化，配合扎实的本地工程化设计（同应用上下文消歧、无感回改自进化词库、按键硬件防抖与轻按长录、无损剪贴板借用与归还），**所有语音、屏幕上下文、词库与历史记录全部留在你的 Mac 本地，即可获得媲美甚至更顺手的输入体验。**

---

## 核心理念与亮点

1. **100% 本地隐私优先，无遥测、无中间服务器**
   - 音频采集、语音转写（ASR）、语义精修（LLM）、个人术语自进化词库全部可以在 `127.0.0.1` 离线完成。
   - **敏感到位**：密码管理器（1Password / Bitwarden / 钥匙串等）、自定义屏蔽应用及 `AXSecureTextField` 密码框一律自动跳过上下文采集与回改学习；API Key 仅存入 macOS Keychain。
2. **上下文消歧 + 中英混排纠错（本地 Qwen3-4B）**
   - 录音前轻量提取**同一前台应用**的近期对话记录、高频专有名词、当前窗口标题与光标前后文（默认严格按 App 隔离，微信/浏览器/IDE 互不串扰），纠正同音字与专有名词误识别（如将“上架 Excel” / “Apple Style”结合语境还原为“上架 Apple Store”），并严格禁止误翻译。
3. **无感回改自进化（Post-Edit Self-Evolution）**
   - 语音上屏后，若你在 10 秒内顺手修正了某个错词，后台在非敏感应用中通过辅助功能（AX）无感捕获差异：
     - 首次修正立即进入本地模型软提示；
     - 累积确认 2 次后自动沉淀入本机替换词典（也可随时在设置中查看、忽略或删改）。
4. **轻按长录 + 防抖长按，适合 1–2 分钟长口述**
   - 基于底层硬件按键时间戳（`CGEvent.timestamp`）与 `160ms` 释放防抖：
     - **短说**：按住说话（`≥ 0.40s`），松手自动确认上屏，无惧键盘轻微抖动断触；
     - **长说**：轻按一下即松手自动锁定为 **「持续录音」**，悬浮条实时显示 `mm:ss` 计时，讲完一两分钟后再按一次结束（中途按 `Esc` 取消）；
     - 超时与 Token 预算按录音时长与字数动态扩容。
5. **剪贴板无损保留（不覆盖你的上一个 `Cmd+C`）**
   - 通过 `PasteboardSnapshot` + `changeCount` 版本校验 + `org.nspasteboard.TransientType` 临时标记完成自动粘贴：等目标编辑器（含 Electron / 浏览器 / 微信等异步应用）读取完毕后自动还原你语音前拷贝的纯文本或富文本，且绝不覆盖期间的新拷贝。
6. **BYOM（自带模型）+ 官方推荐方案**
   - 零强制绑定任何云厂商，默认即可接入本地离线服务，也可随时切换至局域网私有服务或自带 API Key。

---

## 快速安装与使用

### 1. 下载已公证的通用版客户端（macOS 14+ / Apple Silicon & Intel）

前往 [GitHub Releases](https://github.com/zw6234336/LocalVox/releases) 下载最新的 Apple 官方公证包（已通过 Notarization 并离线装订票据）：

- `LocalVox-macOS-universal-v*-notarized.zip`（推荐：解压后将 `VoiceInput.app` 拖入 `/Applications` 直接打开）
- `LocalVox-macOS-universal-v*.dmg`

> 首次启动请在「系统设置 → 隐私与安全性」授予**麦克风**与**辅助功能**权限（辅助功能用于全局快捷键触发、自动粘贴与回改观测）。

### 2. 部署推荐的纯本地离线模型（Apple Silicon Mac，无需联网上传）

默认客户端会直连本机两个 OpenAI 兼容离线端点，推荐模型组合如下：

| 组件 | 推荐本地模型 | 磁盘占用 | 内存建议 | 部署难度 | 端口 | 一键部署脚本 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **本地语音识别 (ASR)** | `CohereLabs/cohere-transcribe-2.0` (MLX) | `~4.0 GB` | `16 GB+` 统一内存 | 简单（两条命令脚本，约 3–5 分钟） | `127.0.0.1:8000` | [Deployment/CohereTranscribe](Deployment/CohereTranscribe/README.md) |
| **本地后处理精修 (LLM，可选)** | `mlx-community/Qwen3-4B-Instruct-2507-4bit` | `~2.1 GB` | 额外约 `3 GB`（双开推荐 `24 GB+`；`16 GB` 轻负载可用） | 简单（两条命令脚本，约 2–3 分钟） | `127.0.0.1:8001` | [Deployment/LocalLLM](Deployment/LocalLLM/README.md) |

> **硬件与部署说明**
> - **完整双本地服务合计约占用 `6.1 GB` 磁盘空间**：无需 Docker 或手动配置 Python 环境，执行下面两条一键脚本即可自动下载模型到 Hugging Face 本地缓存并注册 `launchd` 开机常驻守护进程（运行期全程 `HF_HUB_OFFLINE=1`）。
> - **8 GB–16 GB 内存 Mac**：可只安装**本地 ASR（`:8000`）** 并关闭可选的 LLM 精修（`:8001`），或先使用系统原生识别 / 自带云端 API Key（本地 `0 GB` 模型体积）。

在本机终端依次运行即可注册为开机自动守护服务（`launchd`）：

```bash
# 1. 部署并启动本地 Cohere Transcribe 2.0 语音服务 (:8000)
chmod +x Deployment/CohereTranscribe/*.sh
./Deployment/CohereTranscribe/bootstrap.sh
./Deployment/CohereTranscribe/install-launchd.sh

# 2. 部署并启动本地 Qwen3-4B 后处理纠错服务 (:8001)
chmod +x Deployment/LocalLLM/*.sh
./Deployment/LocalLLM/bootstrap.sh
./Deployment/LocalLLM/install-launchd.sh
```

### 3. 其他可选接入方式

| 方式 | 本地模型体积 | 上手/部署难度 | 说明 |
| :--- | :--- | :--- | :--- |
| **自带云端 API Key** | `0 GB` | **极简（不到 1 分钟）** | 支持 OpenAI、Google Gemini、Groq、阿里云、智谱、字节豆包或任意 OpenAI 兼容接口（密钥仅存本机钥匙串，由 Mac 直连服务商）。 |
| **局域网私有服务器** | 视服务端而定 | **中等** | 在局域网或 Tailscale 中的 Linux/macOS 服务器部署 `Deployment/SenseVoice` 或自己的 Ollama / vLLM / Faster-Whisper，设置页填入地址和模型名即可。 |

---

## 从源码编译与测试

需要 macOS 14+ 与 Xcode：

```bash
# 编译、静态分析并运行全部单元测试（无第三方 Swift 依赖）
xcodebuild -project VoiceInput/VoiceInput.xcodeproj -scheme VoiceInput -destination 'platform=macOS' -configuration Debug build CODE_SIGNING_ALLOWED=NO
xcodebuild -project VoiceInput/VoiceInput.xcodeproj -scheme VoiceInput -destination 'platform=macOS' -configuration Debug analyze CODE_SIGNING_ALLOWED=NO
xcodebuild -project VoiceInput/VoiceInput.xcodeproj -scheme VoiceInput -destination 'platform=macOS' -configuration Debug test CODE_SIGNING_ALLOWED=NO
```

使用自己的 Apple Developer ID 进行签名与公证打包：

```bash
./scripts/release-notarize.sh --sign-only       # 仅 Developer ID 签名与本地打包
./scripts/release-notarize.sh --notarize        # 签名 + 提交 Apple 公证并装订票据
```

---

## 隐私说明

- **默认不上传**：本地模式下所有语音、上下文、剪贴板快照、词典与历史记录均只存在于本机内存中或系统受保护存储区域。
- **无第三方统计 SDK**：项目代码无第三方依赖，欢迎通过源码审计或自行从源码编译使用。

## License

[MIT](LICENSE)
