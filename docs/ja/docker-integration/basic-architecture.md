# 基本構成

Monadic Chat は、言語モデルの API と合わせて、いくつかの Docker コンテナを動かします。AI エージェントはこれらのコンテナでコマンドやコードを実行し、ファイルを扱えるので、API だけではできないことができます。

コンテナは、利用者と AI エージェントの両方が使えます。コマンドを導入して実行し、結果を返すよう、エージェントに自然な言葉で頼めます。

共有フォルダは、お使いのコンピューターとコンテナをつなぎます。エージェントに渡すファイルをここに置き、エージェントが作ったファイルもここに保存されます。

![Monadic Chat の構成](../assets/images/figures/architecture.svg)

## ローカルでの動作 :id=local-operation

- すべての部品（コンテナ、Web サーバー、画面）が 1 台のコンピューターで動きます
- ポートはすべて `127.0.0.1`（localhost）に割り当てられ、そのコンピューターからだけ使えます
- ブラウザーのタブごとに、独立した会話のセッションになります（[マルチタブのセッション管理](../advanced-topics/advanced-configuration.md#multi-tab-sessions)を参照）

## コンテナのエンジン :id=container-engine

Monadic Chat は、`docker` コマンドが使うエンジンを使います。`DOCKER_CONTEXT` で指定されたもの、無ければ `DOCKER_HOST` で指定されたもの、それも無ければ今の Docker の接続先（`docker context use` で選んだもの）です。起動時のコンソールにエンジンと接続先の名前が出て、上部の表示にエンジンの名前が出ます。

- 標準は **Docker Desktop**、Linux では **Docker Engine** も使えます。選ばれているエンジンが Docker Desktop で、動いていないときは、Monadic Chat が起動します。
- `docker` コマンドから使えるほかのエンジンでも動きます。macOS では **Podman** と **Colima**（Lima の仮想マシンで Docker Engine を動かすもの）で動作を確かめています。こうしたエンジンには次が必要です。
  - `docker` コマンドと、その `compose` と `buildx` のプラグイン
  - **開始** を押す前にエンジンを動かしておくこと（Monadic Chat が起動するのは Docker Desktop だけです）
  - コンテナのためのメモリ。エンジンの仮想マシンに 8 GB あれば、すべてのコンテナが動きます
  - ホームフォルダをエンジンと共有すること（`~/monadic` がコンテナから見えるようにするため）
- 使うのはこのコンピューターのエンジンだけです。接続先や `DOCKER_HOST` が `ssh://` や `tcp://` を指すときは使いません。
- イメージはエンジンごとに別です。エンジンを切り替えた後の最初の **開始** では、イメージをもう一度ダウンロードして作ります。

各エンジンのインストールと設定は、それぞれの文書を参照してください。

## 標準の Docker コンテナ :id=standard-containers

### Ruby コンテナ（`monadic-chat-ruby-container`） :id=ruby-container
Monadic Chat のサーバーと Web 画面を動かします。どのアプリにも必要です。
- **ポート**：4567（Web 画面）、3100（MCP サーバー、`MCP_SERVER_ENABLED=true` のとき使用）
- **マウントするフォルダ**：`/monadic/data`（共有フォルダ）、`/monadic/config`、`/monadic/log`

### Python コンテナ（`monadic-chat-python-container`） :id=python-container
アプリのための Python のコード、コマンドラインのツール、JupyterLab を動かします。
- **ポート**：8889（JupyterLab を入れたとき）
- **使うアプリ**：Code Interpreter、Jupyter Notebook、Research Assistant、Math Tutor、Concept Visualizer、Mermaid Grapher、Auto Forge、動画と音声の分析、書庫のファイルの取り込み
- 追加のコンポーネント（LaTeX、Python のライブラリ、ImageMagick）は **アクション → インストールオプション** で加えます。[Python コンテナ](python-container.md)を参照してください。

### Selenium コンテナ（`monadic-chat-selenium-container`） :id=selenium-container
アプリが操作する Chromium ブラウザーを動かし、Web ページを開いたりスクリーンショットを撮ったりします。
- **ポート**：ホストには公開しません。WebDriver（4444）には、ほかのコンテナからだけつながり、ブラウザーは作業画面で見ます
- **使うアプリ**：作業画面のブラウザー、Auto Forge、Mermaid Grapher

### Qdrant コンテナ（`monadic-chat-qdrant-container`） :id=qdrant-container
ベクトルデータベース [Qdrant](https://qdrant.tech) を動かします。書庫とヘルプのデータを保存します。[ベクトルデータベース](vector-database.md)を参照してください。

### Embeddings コンテナ（`monadic-chat-embeddings-container`） :id=embeddings-container
書庫とヘルプの検索のために、`intfloat/multilingual-e5-base` モデルでテキストをベクトルに変換します。CPU で動き、API キーは要りません。

### Privacy コンテナ（`monadic-chat-privacy-container`） :id=privacy-container
[匿名化](../advanced-topics/anonymization.md)のために名前を見つけます。匿名化は、選んだ語を、会話が送る文の中でプレースホルダーに置き換えます。ローカルで動き、API キーは要りません。

### Extractor コンテナ（`monadic-chat-extractor-container`） :id=extractor-container
書庫の品質パックをインストールしたときだけあります（**アクション → インストールオプション → 書庫の品質パックをインストール**）。書庫にファイルを取り込むとき、[Docling](https://github.com/docling-project/docling) で PDF からテキストを取り出します（レイアウトの解析と OCR を含みます）。このコンテナが無いときは、PDF からのテキストの抽出を Python コンテナで行います。このとき OCR は行わないので、スキャンした画像だけの PDF からはテキストを取り出せません。

## アプリごとに必要なコンテナ :id=container-requirements

### 最小構成 :id=minimal-setup
次のアプリは Ruby コンテナだけを使います（Qdrant と Embeddings は常に動いています）。
- Chat
- Voice Chat
- Mail Composer
- Coding Assistant
- Language Practice
- Novel Writer
- Translate

### 拡張機能 :id=extended-functionality

**Python コンテナ**：
- コードの実行（Code Interpreter、Jupyter Notebook）
- LaTeX による図（Concept Visualizer）
- 動画と音声の分析（[動画と音声](../basic-usage/ai-tools.md#video-audio)を参照）
- 書庫へのファイルの取り込み（PDF と Office のファイル）

**Selenium コンテナ**：
- 作業画面のブラウザー（[ブラウザー](../basic-usage/ai-tools.md#browser)を参照）、Auto Forge が作る Web アプリケーションの確かめ
- 図のプレビュー（Mermaid Grapher）

**Qdrant と Embeddings のコンテナ**：
- 書庫
- AI が読む Monadic Chat のマニュアル

?> 独自のコンテナを加える方法は、[Docker コンテナの追加](../advanced-topics/adding-containers.md)を参照してください。

## Ollama との連携（ネイティブ） :id=ollama-integration

Monadic Chat は、ローカルの LLM として [Ollama](https://ollama.com) を使えます。Ollama はコンテナではなくお使いのコンピューターで動き、その GPU を使います（macOS は Metal、Linux と Windows は CUDA）。[https://ollama.com/download](https://ollama.com/download) からインストールし、`ollama pull <model>` でモデルをダウンロードします。[Ollama の利用](../advanced-topics/ollama.md)を参照してください。

## コンテナのネットワーク構成 :id=network-architecture

### ネットワークの設定 :id=network-configuration
- **ネットワーク**：`monadic-chat-network` と `monadic-chat-core-network`（どちらも bridge）
- Python と Selenium のコンテナは `monadic-chat-network` に、Qdrant・embeddings・Privacy・Extractor のコンテナは `monadic-chat-core-network` に、Ruby のコンテナは両方につながります
- 同じネットワークのコンテナどうしは、コンテナ名で互いに接続します。Python と Selenium のコンテナからは、Qdrant・embeddings・Privacy・Extractor のコンテナに接続できません
- Python と Selenium のコンテナからは、このコンピューターで待ち受けているサービス（Ollama など）に接続できます。認証を求めないサービスは、AI が実行するコードにも応えます

### コンテナの起動 :id=container-dependencies
- Start を押すと、Ruby、Python、Selenium、Qdrant、Embeddings、Privacy のコンテナが起動します。Extractor コンテナは、インストールしてあれば起動します
- Web 画面は Ruby コンテナの準備ができるとすぐに開きます。書庫とヘルプの検索は、Qdrant と Embeddings の起動が終わると使えます（初回の起動は、埋め込みのモデルを読み込むので時間がかかります）。ヘルプの検索には、設定ウィンドウの **アクション** にある **ヘルプデータ** からインストールしたヘルプのデータも要ります
- アプリに必要なコンテナが止まっていれば、そのアプリを選んだときに Monadic Chat が起動し直します

### 共有するデータのボリューム :id=shared-volumes
- **共有フォルダ**：`~/monadic/data` は、Ruby、Python、Selenium、Extractor の各コンテナの `/monadic/data` にマウントされます
- **設定とログ**：`/monadic/config` と `/monadic/log` は、Ruby コンテナだけにマウントされます
- Qdrant は、データを Docker のボリューム `monadic-chat-qdrant-data` に保存します

### 時間帯 :id=time-zone
Ruby・Python・Selenium のコンテナは、コンピュータの時間帯に合わせて動きます。今日の日付やファイルの更新時刻など、AI に伝わる日時も、あなたの地域のものになります。作業画面のブラウザーで開いた Web ページは、ふつうのブラウザーと同じように、時間帯の名前（`Asia/Tokyo` など）を読むことができます。コンピュータの時間帯を変えたときは、Monadic Chat を終了して起動し直してください。3 つのコンテナが作り直され、Python コンテナに手で入れたパッケージは消えます（残す方法は[Python コンテナ](python-container.md)を参照）。

## 更新と再ビルド :id=rebuilding-process

- アプリを更新した後の最初の Start で、Ruby コンテナが再ビルドされます（ビルドのキャッシュを使うので短時間です）。ほかのコンテナは、更新で定義が変わったものだけが更新されます
- **アクション → Rubyコンテナをビルド** と **アクション → Pythonコンテナをビルド** は、キャッシュを使わずに一からビルドします
- Start の進み具合はコンソールに表示されます。起動ごとのまとめは `~/monadic/log/docker_startup.log` に書かれます

## 起動時のヘルスチェック :id=startup-health

Start のとき、Monadic Chat は Ruby コンテナが正常（healthy）と報告するまで待ちます。異常と報告されたときは、Ruby コンテナを一度だけ再ビルドして起動し直します。このとき、コンソールには情報として表示されます。

- 待つ長さは、`~/monadic/config/env` の `START_HEALTH_TRIES`（既定は `20`）と `START_HEALTH_INTERVAL`（秒、既定は `2`）で決まります。どちらも設定していないときは、確認の間に待つ時間は合計で最大 40 秒です。間隔は、最初の 4 秒は 0.5 秒、その後は 2 秒です。片方だけを設定すると、もう片方は既定の値になります
- `~/monadic/config/env` に `FORCE_RUBY_REBUILD_NO_CACHE=true` を書くと、Ruby の再ビルドは毎回キャッシュを使いません
