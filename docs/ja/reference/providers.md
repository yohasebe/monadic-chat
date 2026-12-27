# プロバイダーとモデル

Monadic Chatはマルチプロバイダー環境として設計されています。同じアプリとツールが複数のAIプロバイダーで動作するため、同一のタスクを異なるモデルで再現し、結果を比較できます。このページは全体像と索引を示すもので、詳細はリンク先の各ページが正となります。

## 対応プロバイダー

チャットプロバイダー（それぞれ専用のベンダーアダプターを持ちます）:

- **OpenAI** — チャット、コード生成、ビジョン、画像生成、音声認識、音声合成
- **Anthropic Claude** — チャット、コード生成、ビジョン
- **Google Gemini** — チャット、ビジョン、画像生成、動画生成、音楽生成、音声認識、音声合成
- **Mistral AI** — チャット、コード生成、ビジョン、音声合成、音声認識
- **Cohere** — チャット、ビジョン、音声認識
- **xAI Grok** — チャット、コード生成、ビジョン、画像生成、動画生成、音声合成、音声認識
- **DeepSeek** — チャット、ビジョン（画像を扱えないモデルで画像付きのリクエストをすると、ビジョンのモデルに切り替わります）
- **Meta** — チャット、ビジョン、画像と動画の生成、音声認識、ライブ音声会話
- **Ollama** — 手元のマシン上のローカルモデルによるチャット。OllamaはDockerコンテナではなくホストOS上でネイティブに動作します。ビジョンやツール呼び出しへの対応はインストールしたモデルに依存します。[Ollamaの利用](/ja/advanced-topics/ollama.md)を参照してください。

音声のサービス:

- **ElevenLabs** — 音声合成ボイス、Scribe音声認識、Music Generator での ElevenLabs Music。チャットプロバイダーではありません

ネイティブのWeb検索機能を持たないプロバイダーでは、**Tavily** API経由でWeb検索が提供されます。後述の[プロバイダーの比較](#comparing-providers)を参照してください。

## APIキーの設定

クラウドのプロバイダーとサービスには、それぞれの API キーが必要です。Ollama は手元のコンピューターで動くので、キーは要りません（[Ollama の利用](/ja/advanced-topics/ollama.md)を参照）。キーは **設定** ウィンドウ（**開く → 設定**）の **APIキー** の項目で入力するか、`~/monadic/config/env`に直接記述します。パネルとファイルは同じ設定を編集します。キー変数の一覧は[設定リファレンス](/ja/reference/configuration.md#api-keys)を、パネル自体の説明は[コンソールパネル](/ja/basic-usage/console-panel.md)を参照してください。

各プロバイダーのアプリとUIオプションは、そのキーを設定すると選択可能になります。まず1つのキーから始めて、後からプロバイダーを追加していくこともできます。

**Meta**：Meta Model API のキーを使います。Muse Code のサブスクリプションは使えません。利用できるのは 18 歳以上で、使えない国と地域があります。Monadic Chat は、返答を保存しないよう Meta に指定して送ります。Meta は、安全の確認のために内容を一定の間残すことがあり、期間は公開されていません。選べるモデルは、Meta が学習に使わないとしているものだけです。

画像、動画、音声認識のために送ったものも、一定の間 Meta に残ることがあり、期間は公開されていません。動画は 30 日間保存されます。Meta は、実在の人の姿や声を本人の同意なしに作ることを禁じています。動画は、米国のイリノイ州とテキサス州では使えません。

## モデルの選択と固定

アプリが使用するモデルは次の順序で解決されます（優先度の高い順）:

1. アプリの`llm`ブロックで明示された`model` — 固定したいアプリはここで指定します
2. `~/monadic/config/env`の環境変数 — `OPENAI_DEFAULT_MODEL`などプロバイダーごとの`*_DEFAULT_MODEL`変数
3. `model_spec.js`の`providerDefaults` — アプリに同梱される既定モデルセット

[設定優先度](/ja/reference/configuration.md#configuration-priority)と、[モデル設定](/ja/reference/configuration.md#model-settings)の`*_DEFAULT_MODEL`変数の表を参照してください。

Web UIでは、Modelドロップダウンには既定で厳選されたリストが表示されます。**All**トグルを使うと、プロバイダーが提供する全モデルが表示されます。[UIでのモデル選択](/ja/reference/configuration.md#model-selection-in-the-ui)を参照してください。

## プロバイダーの比較 :id=comparing-providers

プロバイダー間の比較を主要なワークフローとして支える機能がいくつかあります:

- **同じアプリを異なるプロバイダーで** — ほとんどの基本アプリは複数のプロバイダーで利用でき、同一のタスクを各プロバイダーで実行できます。[モデル対応状況](/ja/basic-usage/basic-apps.md#app-availability)を参照してください。
- **機能の違い** — ビジョン、ツール呼び出し、Web検索への対応はプロバイダーによって異なります。[プロバイダー機能概要](/ja/basic-usage/basic-apps.md#provider-capabilities)の表では、どのプロバイダーがネイティブWeb検索を使い、どのプロバイダーがTavilyを使うかも確認できます。
- **セカンドオピニオン** — 会話の中で、AI が自分の回答を別のプロバイダーに評価してもらうことを提案できます。[セカンドオピニオン](/ja/basic-usage/ai-tools.md#second-opinion)を参照してください。
- **MCPによるプログラマティックな実験** — Conduit MCPサーバーは`monadic_parallel_query`（同一プロンプトを複数プロバイダーへ並列送信）、`monadic_second_opinion`（プロバイダー横断の採点・批評）、`monadic_confidence`（回答の一致度に基づく信頼度評価）を公開しています。[MCP統合](/ja/advanced-topics/mcp-integration.md#ケイパビリティ一覧)を参照してください。

## ローカル・オフラインの選択肢

- **Ollama**を使うと、オープンウェイトのモデルを完全に手元のマシン上で実行できます。[Ollamaの利用](/ja/advanced-topics/ollama.md)を参照してください。
- **書庫**（ドキュメントの取り込みとRAG）は、ローカルのQdrantベクトルデータベースとローカルの埋め込み推論を使用します。ドキュメントの取り込みと検索にプロバイダーのAPIキーは不要です。[書庫](/ja/apps/knowledge-base.md)と[ベクトルデータベース](/ja/docker-integration/vector-database.md)を参照してください。
