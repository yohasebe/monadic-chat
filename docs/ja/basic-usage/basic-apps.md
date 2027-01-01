# 基本アプリ

以下の基本アプリが使用可能です。いずれかの基本アプリを選択し、パラメータを変更したり、初期プロンプトを書き換えたりすることで、AIエージェントの挙動を調整できます。調整した設定は、外部のJSONファイルにエクスポート／インポートできます。

ほとんどの基本アプリは複数のAIプロバイダーに対応しています。プロバイダーごとのアプリ対応状況は下記の表を参照してください。

独自のアプリを作る方法については[アプリの開発](../advanced-topics/develop_apps.md)を参照してください。

## モデル対応状況 :id=app-availability

以下の表は、各アプリケーションがどのAIモデルプロバイダーで利用可能かを示しています。


| アプリ | OpenAI | Claude | Cohere | DeepSeek | Google Gemini | Meta | xAI Grok | Mistral | Ollama |
|-------|:------:|:------:|:------:|:--------:|:------:|:------:|:----:|:-------:|:------:|
| Chat | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Voice Chat | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Live Conversation | ✅ | | | | ✅ | ✅ | ✅ | | |
| Math Tutor | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | |
| Research Assistant | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | |
| Language Practice | ✅ | | | | ✅ | ✅ | ✅ | | |
| Translate | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Voice Interpreter | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Novel Writer | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Image Generator | ✅ | | | | ✅ | | ✅ | | |
| Video Generator | | | | | ✅ | | ✅ | | |
| Music Generator | | | | | ✅ | | | | |
| Mail Composer | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Mermaid Grapher | ✅ | ✅ | | | ✅ | ✅ | ✅ | | |
| DrawIO Grapher | ✅ | ✅ | | | ✅ | ✅ | ✅ | | |
| Syntax Tree | ✅ | ✅ | | | | | | | |
| Concept Visualizer | ✅ | ✅ | | | | | | | |
| Speech Draft Helper | ✅ | | | | | | | | |
| Code Interpreter | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | |
| Coding Assistant | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Jupyter Notebook | ✅ | ✅ | | | ✅ | ✅ | ✅ | | |
| Auto Forge | ✅ | ✅ | | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Music Tutor | ✅ | ✅ | | | ✅ | ✅ | ✅ | | |
| Music Analyst | | | | | ✅ | | | | |
| Document Generator | | ✅ | | | | | | | |

## アプリと書庫 :id=kb-by-app

会話は文書として[書庫](../apps/knowledge-base.md)に収められ、アプリは書庫全体を検索できます。AI が検索するのは、頼まれたときや明らかに役立つときで、ターンごとには検索しません。設定の「一般」の **AI が使える情報源** でオフにできます。Live Conversation と Language Practice は、アプリの **ツール** のスイッチがオンの間だけ検索します。GPT-Live と Meta では、書庫の一覧は見ますが、検索はしません（[Live Conversation](../apps/chat-apps.md#live-conversation)を参照）。語を伏せている会話は、どのアプリでも保存できません（[匿名化](../advanced-topics/anonymization.md#knowledge-base)）。会話をファイルに残すには **エクスポート** を使います。書庫に収めたものを見るには、サイドバーの **書庫** のタブを開きます。

## アプリでのマニュアルと Wikipedia :id=manual-and-wikipedia

AI は、会話のほかに 2 つの情報源を読めます。Monadic Chat のマニュアルと Wikipedia です。どのアプリでも使えますが、じゃまになる Voice Interpreter では使いません。AI が読むのは、頼まれたときや明らかに役立つときで、読んだページへのリンクを示します。ツールを呼び出せるモデルが必要です。Live Conversation と Language Practice では、**ツール** のスイッチもオンにします。この 2 つのアプリでは、GPT-Live と Meta のときは使えません。

- **マニュアル**：AI はこのドキュメントを検索してページを読み、Monadic Chat についての質問に答えます。AI 自身に何ができるかも含みます（[AI が使えるもの](ai-tools.md)を参照）。読むのは、設定ウィンドウの **アクション** にある **ヘルプデータ** からインストールしたヘルプデータで、検索はこのコンピューターの中で行います。見つけた部分は、会話のほかの内容と同じく、使っている AI に送られます。ヘルプデータが入っていないと AI はマニュアルを読めないので、先にそこからインストールしてください。[ヘルプシステム](../advanced-topics/help-system.md)を参照してください。
- **Wikipedia**：AI は Wikipedia を検索して記事を読みます。言語版は AI が選びます（質問がほかの言語を求めない限り英語版）。検索語と記事名は Wikipedia に送られます。設定の「一般」の **AI が使える情報源** にある **Wikipedia（会話の中で）** でオフにできます。

[語を伏せている](../advanced-topics/anonymization.md)会話でも、AI はどちらも読めます。Wikipedia の検索で送られるのは、伏せた語ではなくプレースホルダーです。


## プロバイダー機能概要 :id=provider-capabilities

| プロバイダー | ビジョンサポート | ツール/関数呼び出し | Web検索 |
|----------|----------------|----------------------|---------|
| OpenAI | ✅ | ✅ | ✅ ネイティブ |
| Claude | ✅ | ✅ | ✅ ネイティブ |
| Gemini | ✅ | ✅ | ✅ ネイティブ |
| Mistral | ✅ | ✅ | ✅ ネイティブ |
| Cohere | ✅ | ✅ | ✅ Tavily |
| xAI Grok | ✅ | ✅ | ✅ ネイティブ |
| DeepSeek | ✅ | ✅ | ✅ ネイティブ |
| Meta | ✅ | ✅ | ✅ ネイティブ |
| Ollama | モデル依存 | モデル依存 | ✅ Tavily |

## アプリカテゴリ

各アプリの詳細は個別ページにまとめられています。機能の説明や使い方のヒントは以下のリンク先を参照してください。

### チャット・アシスタントアプリ :id=chat-assistant-apps

標準チャットや音声チャットから、数学の学習支援、Web検索を使ったリサーチまでを含む汎用会話アプリです。詳細は[チャット・アシスタントアプリ](../apps/chat-apps.md)を参照してください。

- Chat
- Voice Chat
- Live Conversation
- Math Tutor
- Research Assistant

### 語学学習アプリ

音声での会話練習、テキストの翻訳、音声の通訳を行う語学学習向けアプリです。詳細は[語学学習アプリ](../apps/language-apps.md)を参照してください。

- Language Practice
- Translate
- Voice Interpreter

### 文章・ドキュメント作成アプリ

小説の共同執筆、メールやスピーチ原稿の作成、Officeドキュメント（Excel、PowerPoint、Word、PDF）の生成を行うアプリです。詳細は[文章・ドキュメント作成アプリ](../apps/writing-apps.md)を参照してください。

- Novel Writer
- Mail Composer
- Speech Draft Helper
- Document Generator

### Image Generator

テキストの説明から画像を生成し、自然な言葉の指示で画像を編集できます。詳細は[Image Generator](../apps/image-generator.md)を参照してください。

### Video Generator

テキストの説明や画像から動画を作れます。詳細は[Video Generator](../apps/video-generator.md)を参照してください。

### Music Generator

テキストの説明から音楽を生成します。ボーカルと歌詞を含むフル楽曲と、高速なインストゥルメンタルクリップの両方に対応しています。詳細は[Music Generator](../apps/music-generator.md)を参照してください。

### 図解・可視化アプリ

Mermaid.js、Draw.io、RSyntaxTree、LaTeX/TikZ を使って自然言語の説明から図を作成するアプリです。ライブブラウザプレビューと視覚的な自己検証に対応しています。詳細は[図解・可視化アプリ](../apps/diagram-apps.md)を参照してください。

- Mermaid Grapher
- DrawIO Grapher
- Syntax Tree
- Concept Visualizer

### コーディング・ノートブックアプリ

サンドボックス化されたDocker環境でのコードの作成・実行、共有フォルダのファイル操作、Jupyter Notebookの構築を行うアプリです。詳細は[コーディング・ノートブックアプリ](../apps/coding-apps.md)を参照してください。

- Code Interpreter
- Coding Assistant
- Jupyter Notebook

### Music Tutor と Music Analyst

演奏可能なサンプルとバッキングトラックで音楽理論を実践的に学び、録音された演奏を計測された特徴量と解釈的な批評の両面から評価できます。詳細は[Music Tutor と Music Analyst](../apps/music-apps.md)を参照してください。

- Music Tutor
- Music Analyst

### Auto Forge

説明をもとに、1 つのファイルでできた Web アプリケーションやコマンドラインのツールを作ります。詳細は [Auto Forge](../apps/auto_forge.md) を参照してください。
