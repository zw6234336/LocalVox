# LocalVox

**English** | [简体中文](README.zh-CN.md) | [日本語](README.ja.md) | [한국어](README.ko.md)

**Local-first, privacy-preserving macOS voice input that rivals cloud dictation — running offline on your Mac.**

LocalVox is a native macOS menu bar voice input app built with Swift and AppKit. As on-device speech and language models keep improving, pairing them with thoughtful systems engineering — same-app context disambiguation, passive post-edit dictionary evolution, hardware key-event debouncing with tap-to-lock continuous recording, and lossless clipboard preservation — lets **100% of your audio, screen context, vocabulary, and history stay local on your Mac while matching or surpassing cloud dictation workflows.**

---

## Key Features

1. **100% Local & Privacy-First — Zero Telemetry, No Middleman Servers**
   - Audio capture, ASR transcription, LLM refinement, and self-evolving vocabulary can all run offline over `127.0.0.1`.
   - **Built-in Sensitive Context Guardrails**: Password managers (1Password, Bitwarden, Keychain Access, etc.), user-blocked apps, and `AXSecureTextField` password inputs are always excluded from context capture and post-edit observation; API keys are stored only in macOS Keychain.
2. **Same-App Context Disambiguation (Local Qwen3-4B)**
   - Before recording steals focus, LocalVox performs lightweight, per-app isolated capture of recent dictation utterances, recurring technical/product topic terms, active window title, and text surrounding the cursor via Accessibility APIs (never leaking WeChat/browser/IDE conversations across apps) to fix homophones and domain terms without unwanted translation.
3. **Passive Self-Evolving Vocabulary (Post-Edit Learning)**
   - If you tweak a misrecognized word right after injection (within 10 seconds) inside any non-sensitive app, a lightweight AX observer captures the diff silently:
     - On the first correction, it immediately feeds a soft hint to the local refiner;
     - After 2 matching corrections, it promotes the rule into your local replacement dictionary automatically (viewable, editable, and dismissible anytime).
4. **Tap-to-Lock Long Dictation + Anti-Bounce Hold-to-Talk**
   - Driven by hardware `CGEvent.timestamp` timing and a `160ms` release debounce:
     - **Quick phrases**: Hold your hotkey (`>= 0.40s`) and release smoothly to inject without accidental key-bounce cutoffs;
     - **Long thoughts (1–2+ minutes)**: Tap and release immediately to lock **Hands-Free Continuous Recording** with a live `mm:ss` timer, then tap again when finished (or press `Esc` to cancel);
     - ASR and LLM timeout/token budgets scale dynamically with audio duration and transcript length.
5. **Lossless Clipboard Preservation**
   - Snapshots both plain text and rich pasteboard formats (`PasteboardSnapshot`), injects via `Cmd+V` marked with `org.nspasteboard.TransientType`, waits for asynchronous editors (Electron, browsers, chat apps) to consume the paste, and restores your pre-dictation clipboard safely via `changeCount` verification without ever overwriting newer copies.
6. **BYOM (Bring Your Own Model) + Curated Local Defaults**
   - Zero vendor lock-in: works offline out of the box with local endpoints, private LAN inference servers, or any custom/cloud OpenAI-compatible provider using your own API key.

---

## Quick Start

### 1. Download the Apple-Notarized Universal App (macOS 14+ / Apple Silicon & Intel)

Download the latest Apple-notarized and stapled release from [GitHub Releases](https://github.com/zw6234336/LocalVox/releases):

- `LocalVox-macOS-universal-v*-notarized.zip` (Recommended: unzip and move the app into `/Applications`)
- `LocalVox-macOS-universal-v*.dmg`

> On first launch, grant **Microphone** and **Accessibility** permissions in **System Settings → Privacy & Security** so LocalVox can monitor global hotkeys, inject text, and observe optional post-edits.

### 2. Deploy Recommended Offline Local Models (Apple Silicon Mac)

By default, LocalVox connects locally to two offline OpenAI-compatible services on loopback:

| Component | Recommended Model | Disk Size | RAM Guidance | Setup Difficulty | Port | Setup Guide |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Local ASR** | `CohereLabs/cohere-transcribe-2.0` (MLX) | `~4.0 GB` | `16 GB+` unified RAM | Easy (2-command script, ~3–5 min) | `127.0.0.1:8000` | [Deployment/CohereTranscribe](Deployment/CohereTranscribe/README.md) |
| **Local LLM Refiner (Optional)** | `mlx-community/Qwen3-4B-Instruct-2507-4bit` | `~2.1 GB` | `+3 GB` (`24 GB+` recommended for both; usable on `16 GB` with light multitasking) | Easy (2-command script, ~2–3 min) | `127.0.0.1:8001` | [Deployment/LocalLLM](Deployment/LocalLLM/README.md) |

> **Hardware & Setup Difficulty Notes**
> - **Both local services together (`~6.1 GB` disk total)**: No Docker or manual Python configuration required — run the two scripts below once to download weights into your Hugging Face cache and register `launchd` background daemons.
> - **8 GB–16 GB Macs**: You can run **Local ASR only** (`:8000`) and disable or skip the optional LLM refiner (`:8001`), or start with Apple Speech / BYOM Cloud Key (`0 GB` local weights).

Install both as background `launchd` services:

```bash
# 1. Bootstrap & start local Cohere Transcribe 2.0 ASR (:8000)
chmod +x Deployment/CohereTranscribe/*.sh
./Deployment/CohereTranscribe/bootstrap.sh
./Deployment/CohereTranscribe/install-launchd.sh

# 2. Bootstrap & start local Qwen3-4B LLM refiner (:8001)
chmod +x Deployment/LocalLLM/*.sh
./Deployment/LocalLLM/bootstrap.sh
./Deployment/LocalLLM/install-launchd.sh
```

### 3. Alternative Endpoints (BYOM)

| Mode | Local Disk | Setup Difficulty | Notes |
| :--- | :--- | :--- | :--- |
| **Bring Your Own Cloud API Key** | `0 GB` | **Very Easy (< 1 min)** | Paste an OpenAI, Google Gemini, Groq, Alibaba DashScope, Zhipu GLM, ByteDance Doubao, or custom key in Settings (stored only in macOS Keychain; requests go straight from your Mac to your provider). |
| **Private LAN / Self-Hosted Server** | Depends on host | **Medium** | Run `Deployment/SenseVoice` or your own OpenAI-compatible server (Ollama, vLLM, Faster-Whisper, etc.) on a Linux/macOS host on your LAN/Tailscale and point Settings to its URL and model name. |

---

## Building from Source

Requires macOS 14+ and Xcode (zero third-party Swift package dependencies):

```bash
xcodebuild -project VoiceInput/VoiceInput.xcodeproj -scheme VoiceInput -destination 'platform=macOS' -configuration Debug build CODE_SIGNING_ALLOWED=NO
xcodebuild -project VoiceInput/VoiceInput.xcodeproj -scheme VoiceInput -destination 'platform=macOS' -configuration Debug analyze CODE_SIGNING_ALLOWED=NO
xcodebuild -project VoiceInput/VoiceInput.xcodeproj -scheme VoiceInput -destination 'platform=macOS' -configuration Debug test CODE_SIGNING_ALLOWED=NO
```

Package, Developer ID sign, and notarize with your own Apple Developer certificate:

```bash
./scripts/release-notarize.sh --sign-only       # Developer ID sign + package ZIP/DMG
./scripts/release-notarize.sh --notarize        # Sign + Apple Notarize + Staple
```

---

## Privacy Guarantee

- **Zero Unsolicited Uploads**: In local mode, voice recordings, captured editor context, clipboard snapshots, custom vocabulary, and transcription history never leave your Mac.
- **Auditable Native Code**: Pure Swift/AppKit codebase with zero analytics SDKs or third-party trackers.

## License

[MIT](LICENSE)
