# LocalVox

[English](README.md) | [简体中文](README.zh-CN.md) | **日本語** | [한국어](README.ko.md)

**ローカルファーストでプライバシーを守る、クラウド音声入力に匹敵する macOS 向けオフライン音声入力アプリ。**

LocalVox は Swift / AppKit で構築されたネイティブの macOS メニューバー音声入力ツールです。オンデバイス音声モデルとローカル LLM の進化に加え、徹底したエンジニアリング（同一アプリ内コンテキスト補正、無意識の後編集からの自己進化辞書、ハードウェアタイムスタンプに基づくチャタリング防止・タップロック長時間録音、クリップボードの無損失退避と復元）を組み合わせることで、**音声・画面コンテキスト・辞書・履歴を一切外部へ送信せず、クラウド製品に匹敵する快適な音声入力をあなたの Mac 上だけで実現します。**

---

## 主な特徴

1. **100% ローカル優先・ゼロテレメトリ・仲介サーバーなし**
   - 音声録音、音声認識（ASR）、テキスト補正（LLM）、自己進化辞書まで、すべて `127.0.0.1` 上で完全オフライン動作が可能です。
   - **厳格なプライバシー保護**：パスワードマネージャー（1Password、Bitwarden、キーチェーンアクセス等）、ユーザー指定の除外アプリ、および `AXSecureTextField` パスワード欄ではコンテキスト取得と学習を自動停止します。API キーも macOS キーチェーンのみに保存されます。
2. **同一アプリコンテキスト補正（ローカル Qwen3-4B）**
   - 録音開始直前に、**現在の前面アプリに限定した**直近の発話履歴・頻出専門用語・ウィンドウタイトル・カーソル前後テキストをアクセシビリティ経由で軽量取得（アプリ間での履歴混在は完全に遮断）し、同音異義語や英単語・技術用語の誤認識を文脈から精密に補正します（不要な自動翻訳は行いません）。
3. **無意識の後編集による自己進化辞書（Post-Edit Self-Evolution）**
   - テキスト貼り付け後 10 秒以内に手で誤変換を直した場合、非機密アプリ内で差分をバックグラウンド学習します：
     - 1 回目の修正からローカルモデルへのソフトヒントとして即座に反映；
     - 2 回の同種修正が蓄積するとローカル置換辞書へ自動登録（設定画面からいつでも編集・無視・削除が可能）。
4. **ワンタップ長時間録音ロック＋チャタリング防止長押し**
   - ハードウェアの `CGEvent.timestamp` と `160ms` リリースデバウンスにより誤切断を防ぎます：
     - **短文入力**：ホットキーを押したまま話し（`0.40s` 以上）、離すと安定して確定入力；
     - **長文ディクテーション（1〜2 分以上）**：軽くワンタップして離すだけで **「継続録音」ロックモード** に入り、フローティングパネルに経過時間 `mm:ss` を表示。話し終えたらもう一度キーを押して完了（途中で `Esc` を押すとキャンセル）；
     - 録音時間・文字数に応じて ASR / LLM のタイムアウトとトークン上限を自動拡張します。
5. **クリップボードの無損失保持（直前のコピーを消さない）**
   - `PasteboardSnapshot` でプレーンテキストだけでなく RTF 等のリッチデータも退避し、`org.nspasteboard.TransientType` 付きで `Cmd+V` 貼り付けを実行。Electron やブラウザ等の非同期エディタが読み取るのを待ってから `changeCount` を検証し、直前にコピーしていた内容だけを安全に復元します（待機中に新しくコピーした場合は上書きしません）。
6. **BYOM（モデル自由選択）＋ 推奨ローカル構成**
   - 特定のクラウドベンダーに縛られず、推奨ローカル構成のままオフラインで使うことも、自宅サーバーや独自の API キーへ切り替えることも可能です。

---

## クイックスタート

### 1. Apple 公証済みユニバーサル版のダウンロード（macOS 14+ / Apple Silicon & Intel 対応）

[GitHub Releases](https://github.com/zw6234336/LocalVox/releases) から Apple 公証（Notarization）・チケット添付済みの最新パッケージを取得してください：

- `LocalVox-macOS-universal-v*-notarized.zip`（推奨：解凍後、`Applications` フォルダへ移動して起動）
- `LocalVox-macOS-universal-v*.dmg`

> 初回起動時は「システム設定 → プライバシーとセキュリティ」で **マイク** と **アクセシビリティ** の権限を許可してください（グローバルホットキー制御・自動貼り付け・後編集学習に使用します）。

### 2. 推奨オフラインローカルモデルのセットアップ（Apple Silicon Mac）

デフォルトでローカルループバックの 2 つの OpenAI 互換エンドポイントに接続します：

| コンポーネント | 推奨ローカルモデル | ディスク容量 | メモリ目安 | セットアップ難易度 | ポート | セットアップ手順 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **ローカル ASR** | `CohereLabs/cohere-transcribe-2.0` (MLX) | `約 4.0 GB` | `16 GB+` ユニファイドメモリ | 簡単（2コマンドのスクリプト・約 3〜5 分） | `127.0.0.1:8000` | [Deployment/CohereTranscribe](Deployment/CohereTranscribe/README.md) |
| **ローカル LLM 補正（任意）** | `mlx-community/Qwen3-4B-Instruct-2507-4bit` | `約 2.1 GB` | 追加 `約 3 GB`（併用時は `24 GB+` 推奨、`16 GB` でも軽負荷時は利用可） | 簡単（2コマンドのスクリプト・約 2〜3 分） | `127.0.0.1:8001` | [Deployment/LocalLLM](Deployment/LocalLLM/README.md) |

> **ハードウェア・構築難易度の目安**
> - **両ローカルサービス併用時の合計ディスク容量は約 `6.1 GB`**：Docker や手動の Python 環境構築は不要です。以下のスクリプトを実行するだけで Hugging Face キャッシュへ重みを取得し、`launchd` 常駐デーモンとして自動登録されます。
> - **8 GB〜16 GB メモリ Mac**：**ローカル ASR（`:8000`）のみ**を導入して LLM 補正（`:8001`）をオフにするか、まずは Apple Speech／クラウド API キー持ち込み（ローカルモデル `0 GB`）でお使いいただけます。

以下のコマンドで `launchd` バックグラウンド常駐サービスとして登録・起動できます：

```bash
# 1. ローカル Cohere Transcribe 2.0 ASR サービスを起動 (:8000)
chmod +x Deployment/CohereTranscribe/*.sh
./Deployment/CohereTranscribe/bootstrap.sh
./Deployment/CohereTranscribe/install-launchd.sh

# 2. ローカル Qwen3-4B テキスト補正サービスを起動 (:8001)
chmod +x Deployment/LocalLLM/*.sh
./Deployment/LocalLLM/bootstrap.sh
./Deployment/LocalLLM/install-launchd.sh
```

### 3. その他の接続方法（BYOM）

| 構成パターン | ローカルモデル容量 | 導入難易度 | 補足 |
| :--- | :--- | :--- | :--- |
| **クラウド API キー持ち込み** | `0 GB` | **非常に簡単（1 分未満）** | OpenAI、Google Gemini、Groq、Alibaba DashScope、Zhipu GLM、ByteDance Doubao 等に対応（キーは macOS キーチェーンのみに保存、Mac から直接プロバイダーへ送信）。 |
| **LAN / セルフホストサーバー** | サーバー依存 | **中級** | 家庭内や Tailscale 上の Linux/macOS マシンで `Deployment/SenseVoice` や Ollama / vLLM / Faster-Whisper 等を起動し、設定画面で URL とモデル名を指定します。 |

---

## ソースからのビルドとテスト

macOS 14+ および Xcode が必要です（外部 Swift ライブラリ依存ゼロ）：

```bash
xcodebuild -project VoiceInput/VoiceInput.xcodeproj -scheme VoiceInput -destination 'platform=macOS' -configuration Debug build CODE_SIGNING_ALLOWED=NO
xcodebuild -project VoiceInput/VoiceInput.xcodeproj -scheme VoiceInput -destination 'platform=macOS' -configuration Debug analyze CODE_SIGNING_ALLOWED=NO
xcodebuild -project VoiceInput/VoiceInput.xcodeproj -scheme VoiceInput -destination 'platform=macOS' -configuration Debug test CODE_SIGNING_ALLOWED=NO
```

ご自身の Apple Developer ID 証明書を使った署名・Apple 公証パッケージ作成：

```bash
./scripts/release-notarize.sh --sign-only       # Developer ID 署名＋ZIP/DMG 作成
./scripts/release-notarize.sh --notarize        # 署名＋Apple 公証申請＋チケット添付
```

---

## プライバシーポリシー

- **無断アップロードなし**：ローカルモードでは音声データ、画面コンテキスト、クリップボード、個人辞書、履歴のすべてが Mac 内部に留まります。
- **追跡 SDK ゼロ**：解析 SDK や外部トラッカーは一切含まれていません。ソースコードをご自身で確認・ビルドしてご利用いただけます。

## License

[MIT](LICENSE)
