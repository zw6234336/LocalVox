# LocalVox

[English](README.md) | [简体中文](README.zh-CN.md) | [日本語](README.ja.md) | **한국어**

**클라우드 받아쓰기에 필적하는 로컬 우선(Local-First) · 프라이버시 중심 macOS 음성 입력기.**

LocalVox 는 Swift 와 AppKit 으로 제작된 네이티브 macOS 메뉴 막대 음성 입력 앱입니다. 빠르게 발전하는 온디바이스 음성·언어 모델과 탄탄한 시스템 엔지니어링(동일 앱 문맥 보정, 무의식적 수정 학습 자가 진화 사전, 하드웨어 타임스탬프 기반 채터링 방지 및 탭 잠금 장시간 녹음, 손실 없는 클립보드 보존·복원)을 결합하여, **음성 데이터·화면 문맥·단어장·기록을 단 한 바이트도 외부 서버로 보내지 않고 Mac 로컬 환경에서 클라우드 수준 이상의 사용성을 제공합니다.**

---

## 주요 특징

1. **100% 로컬 프라이버시 우선 · 원격 측정 및 중계 서버 없음**
   - 음성 녹음, 음성 인식(ASR), 문맥 후처리(LLM), 자가 진화 단어장까지 모두 `127.0.0.1` 에서 완전 오프라인으로 동작할 수 있습니다.
   - **민감 영역 자동 차단**: 비밀번호 관리자(1Password, Bitwarden, 키체인 접근 등), 사용자 차단 앱, `AXSecureTextField` 비밀번호 입력창에서는 문맥 수집과 후편집 학습을 자동으로 건너뜁니다. API 키도 macOS 키체인에만 저장됩니다.
2. **동일 앱 문맥 기반 오인식 교정 (로컬 Qwen3-4B)**
   - 녹음 직전 현재 활성화된 앱 내부의 최근 발화 기록, 주요 고유명사/기술 용어, 창 제목, 커서 앞뒤 텍스트만 가볍게 참조(메신저·브라우저·IDE 간 기록 절대 분리)하여 동음이의어와 혼용 영문 용어를 문맥에 맞게 교정하며, 불필요한 번역을 하지 않습니다.
3. **수정 내용 자동 학습 & 단어장 자가 진화**
   - 음성 입력 직후 10초 이내에 오타를 직접 고치면 백그라운드 AX 관찰자가 차이를 조용히 감지합니다:
     - 첫 번째 수정부터 로컬 모델의 소프트 힌트로 즉시 반영;
     - 동일 패턴이 2회 누적되면 로컬 치환 사전에 자동 승격 등록(설정 창에서 언제든 편집·무시·삭제 가능).
4. **가벼운 탭으로 장시간 녹음 잠금 + 떨림 방지 길게 누르기**
   - 하드웨어 `CGEvent.timestamp` 와 `160ms` 릴리스 디바운스를 결합해 1~2분 이상의 장문 입력도 끊기지 않습니다:
     - **짧은 문장**: 단축키를 누른 채 말하고(`>= 0.40s`) 떼면 자동 입력(키보드 접점 미세 떨림 자동 무시);
     - **긴 발화 (1~2분 이상)**: 키를 짧게 한 번 눌렀다 떼면 즉시 **「지속 녹음」 잠금 모드**로 전환되며 플로팅 바에 실시간 `mm:ss` 타이머를 표시합니다. 말을 마친 뒤 한 번 더 누르면 전체 내용이 한 번에 입력됩니다(`Esc` 로 취소 가능);
     - 오디오 길이와 글자 수에 따라 ASR/LLM 타임아웃과 토큰 한도를 동적으로 확장합니다.
5. **클립보드 무손실 보호 (이전 `Cmd+C` 내용 유지)**
   - `PasteboardSnapshot` 으로 일반 텍스트와 서식(RTF 등)을 함께 백업하고, `org.nspasteboard.TransientType` 플래그를 붙여 `Cmd+V` 를 수행한 뒤 Electron·브라우저 등 비동기 편집기가 읽기를 마칠 때까지 대기한 후 `changeCount` 를 검증해 기존 클립보드만 안전하게 복원합니다(대기 중 새로 복사한 내용은 절대 덮어쓰지 않습니다).
6. **BYOM(사용자 모델 자유 연동) + 추천 오프라인 구성**
   - 특정 클라우드 서비스에 종속되지 않으며, 로컬 기본 모델로 오프라인 실행하거나 사설 LAN 서버 및 개인 API 키를 자유롭게 연결할 수 있습니다.

---

## 빠른 시작

### 1. Apple 공증 유니버설 앱 다운로드 (macOS 14+ / Apple Silicon & Intel)

[GitHub Releases](https://github.com/zw6234336/LocalVox/releases) 에서 Apple 공증(Notarization) 및 오프라인 티켓 스테이플링이 완료된 최신 패키지를 받으세요:

- `LocalVox-macOS-universal-v*-notarized.zip` (권장: 압축 해제 후 `/Applications` 로 이동해 실행)
- `LocalVox-macOS-universal-v*.dmg`

> 첫 실행 시 **시스템 설정 → 개인정보 보호 및 보안** 에서 **마이크** 및 **손쉬운 사용(Accessibility)** 권한을 허용하면 전역 단축키, 자동 붙여넣기, 수정 학습 기능이 정상 동작합니다.

### 2. 추천 로컬 오프라인 모델 설치 (Apple Silicon Mac)

기본 설정은 로컬 루프백의 두 OpenAI 호환 오프라인 엔드포인트에 연결됩니다:

| 구성 요소 | 추천 모델 | 디스크 용량 | 메모리 권장 | 설치 난이도 | 포트 | 설치 가이드 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **로컬 ASR** | `CohereLabs/cohere-transcribe-2.0` (MLX) | `약 4.0 GB` | `16 GB+` 통합 메모리 | 쉬움 (명령어 2줄 스크립트, 약 3~5분) | `127.0.0.1:8000` | [Deployment/CohereTranscribe](Deployment/CohereTranscribe/README.md) |
| **로컬 LLM 교정 (선택)** | `mlx-community/Qwen3-4B-Instruct-2507-4bit` | `약 2.1 GB` | 추가 `약 3 GB` (동시 구동 시 `24 GB+` 권장, `16 GB` 도 가벼운 작업 시 가능) | 쉬움 (명령어 2줄 스크립트, 약 2~3분) | `127.0.0.1:8001` | [Deployment/LocalLLM](Deployment/LocalLLM/README.md) |

> **하드웨어 및 설치 난이도 안내**
> - **두 로컬 서비스 동시 설치 시 디스크 총 약 `6.1 GB` 필요**: Docker 나 수동 Python 설정 없이 아래 스크립트만 실행하면 Hugging Face 캐시로 가중치를 내려받고 `launchd` 백그라운드 데몬을 자동 등록합니다.
> - **8 GB~16 GB 메모리 Mac**: **로컬 ASR(`:8000`)만** 설치하고 선택적 LLM 교정(`:8001`)을 끄거나, Apple Speech 및 개인 클라우드 API 키 모드(로컬 모델 `0 GB`)로 바로 시작할 수 있습니다.

아래 명령으로 `launchd` 백그라운드 데몬을 한 번에 등록·실행할 수 있습니다:

```bash
# 1. 로컬 Cohere Transcribe 2.0 음성 인식 서버 시작 (:8000)
chmod +x Deployment/CohereTranscribe/*.sh
./Deployment/CohereTranscribe/bootstrap.sh
./Deployment/CohereTranscribe/install-launchd.sh

# 2. 로컬 Qwen3-4B 문맥 후처리 서버 시작 (:8001)
chmod +x Deployment/LocalLLM/*.sh
./Deployment/LocalLLM/bootstrap.sh
./Deployment/LocalLLM/install-launchd.sh
```

### 3. 기타 연동 옵션 (BYOM)

| 방식 | 로컬 용량 | 설치/사용 난이도 | 설명 |
| :--- | :--- | :--- | :--- |
| **개인 클라우드 API 키 연동** | `0 GB` | **매우 쉬움 (1분 미만)** | 설정에 OpenAI, Google Gemini, Groq, Alibaba DashScope, Zhipu GLM, ByteDance Doubao 또는 커스텀 API 키만 입력하면 됩니다(키는 macOS 키체인에만 보관, 중계 서버 없이 직접 통신). |
| **사설 LAN / 자체 호스팅 서버** | 호스트에 따름 | **보통** | LAN 또는 Tailscale 내 Linux/macOS 서버에 `Deployment/SenseVoice` 나 Ollama, vLLM, Faster-Whisper 등을 띄운 뒤 설정에서 URL 과 모델명을 지정합니다. |

---

## 소스 코드 빌드 및 테스트

macOS 14+ 및 Xcode 가 필요합니다(외부 Swift 패키지 의존성 없음):

```bash
xcodebuild -project VoiceInput/VoiceInput.xcodeproj -scheme VoiceInput -destination 'platform=macOS' -configuration Debug build CODE_SIGNING_ALLOWED=NO
xcodebuild -project VoiceInput/VoiceInput.xcodeproj -scheme VoiceInput -destination 'platform=macOS' -configuration Debug analyze CODE_SIGNING_ALLOWED=NO
xcodebuild -project VoiceInput/VoiceInput.xcodeproj -scheme VoiceInput -destination 'platform=macOS' -configuration Debug test CODE_SIGNING_ALLOWED=NO
```

본인의 Apple Developer ID 인증서로 서명 및 Apple 공증 패키지를 빌드하려면:

```bash
./scripts/release-notarize.sh --sign-only       # Developer ID 서명 및 ZIP/DMG 생성
./scripts/release-notarize.sh --notarize        # 서명 + Apple 공증 제출 + 스테이플링
```

---

## 개인정보 보호 약속

- **무단 업로드 없음**: 로컬 모드에서는 음성, 화면 문맥, 클립보드, 개인 사전 및 기록이 Mac 밖으로 전송되지 않습니다.
- **분석 SDK 없음**: 서드파티 트래커나 원격 분석 도구가 전혀 포함되어 있지 않아 코드를 직접 검증하고 빌드할 수 있습니다.

## License

[MIT](LICENSE)
