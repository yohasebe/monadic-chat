# Monadic Chat コンソールパネル

## コンソールボタン項目

![コンソールの窓](../assets/images/figures/console-window.svg)

コンソールパネルはMonadic Chatのメイン制御インターフェースです。現在のステータス（停止中、起動中、起動済みなど）を表示し、一般的な操作へのクイックアクセスボタンを提供します。

**開始** <br />
Monadic Chatを起動します。初回起動時はDocker上での環境構築のため少し時間がかかります。

**停止** <br />
Monadic Chatを停止します。

**再起動** <br />
Monadic Chatを再起動します。

**ブラウザ** <br />
Monadic Chatを **ブラウザモード** で選んだブラウザ（内部ブラウザのウィンドウか、既定のWebブラウザ）で開きます。アドレス `http://localhost:4567` は、[アプリから開いたブラウザ](./web-interface.md#external-browser-mode)でだけ開けます。

**共有フォルダ** <br />
ホストコンピュータとDockerコンテナ間で共有されるフォルダーを開きます。共有フォルダはファイルのインポートやエクスポート、追加アプリの導入に使用します。フォルダ構成と各サブフォルダ（`apps`、`helpers`、`scripts`）の役割については[共有フォルダ](../docker-integration/shared-folder.md)を参照してください。

**設定** <br />
下記の[設定パネル](#settings-panel)を開きます。

**終了** <br />
Monadic Chatを終了します。

## コンソールメニュー項目

![ファイル メニュー](../assets/images/figures/menu-file.svg)

コンソールには、File、Edit、Actions、Open、Help、Window のメニューがあります。macOS では、File メニューは Monadic Chat という名前で表示されます。Edit には通常の編集のコマンド、Help には文書を開くコマンド、Window には Minimize、Close、Reload があります。

### アクション メニュー :id=actions-menu

![アクション メニュー](../assets/images/figures/menu-actions.svg)

ビルドのコマンドは Monadic Chat が止まっているとき、JupyterLab のコマンドは JupyterLab を入れて動いているとき、ドキュメント DB のコマンドは止まっているときに使えます。

**インストールオプション** <br />
設定ウィンドウのインストールオプションの項目を開きます。サービスコンテナにインストールするオプションパッケージ（LaTeX、Pythonライブラリ、伏せる名前を探す追加言語など）を選択できます。

**Start** <br />
Monadic Chatを起動します。初回起動時はDocker上での環境構築のため少し時間がかかります。

**Stop** <br />
Monadic Chatを停止します。

**Restart** <br />
Monadic Chatを再起動します。

**すべてビルド** <br />
Ruby と Python のイメージをビルドのキャッシュなしでビルドし、ほかのビルド済みのイメージをダウンロードし、ユーザーが定義したコンテナもビルドします。書庫のデータは残ります。

**Rubyコンテナをビルド** <br />
Monadic Chat を動かすイメージとコンテナ（`monadic-chat-ruby-container`）を、ビルドのキャッシュなしでビルドします。

**Pythonコンテナをビルド** <br />
AI エージェントが使うイメージとコンテナ（`monadic-chat-python-container`）を、ビルドのキャッシュなしでビルドします。

**ユーザーコンテナをビルド** <br />
ユーザーが定義したコンテナ（[Dockerコンテナの追加](../advanced-topics/adding-containers.md)を参照）を、ビルドのキャッシュなしでビルドします。通常の Start ではビルドされないので、定義を追加・変更した後はこのコマンドを使います。

**プライバシーコンテナをビルド** <br />
[匿名化](../advanced-topics/anonymization.md)のために名前を探すコンテナ（`monadic-chat-privacy-container`）のイメージをダウンロードします。`PRIVACY_FILTER=false` を設定していないときに使えます。

**Extractor コンテナをビルド** <br />
書庫の品質パックが使うコンテナ（`monadic-chat-extractor-container`）のイメージをダウンロードします。品質パックをインストールしているときに使えます。

**JupyterLab を開く** <br />
JupyterLab をブラウザーで開きます。動いていなければ、先に起動します。JupyterLab はインストールオプションです。詳細は[JupyterLabとの連携](../docker-integration/jupyterlab.md)を参照してください。

**JupyterLabを停止** <br />
JupyterLabを停止します。

**ドキュメントDBをインポート** <br />
ドキュメント DB（書庫に保存した会話・PDF・その他の書庫エントリすべて）を、共有フォルダ内の書き出したファイルから取り込みます。ファイルに入っている書庫の原本が、今の原本と置き換わります（原本を含まない以前のファイルでは、DB だけが置き換わります）。会話の履歴はドキュメント DB に含まれず、変わりません。実行前に、現在の DB を置き換えることを警告する確認ダイアログ（**置き換えてインポート**）が表示されます。受け入れられるファイル名は `monadic-qdrant.tar.gz`（平文）または `monadic-qdrant.tar.gz.enc`（暗号化、エクスポート時のパスフレーズを入力するよう促されます）です。パスフレーズが違うとき、ファイルを展開できないときやドキュメント DB が入っていないとき、ディスクの空きが足りないときは何も取り込まれず、今の DB はそのまま残ります。新しい DB が入る前に止まったインポートは、次の開始のときに取り消されます。

**ドキュメントDBをエクスポート** <br />
ドキュメント DB 全体を、書庫に取り込んだ原本とともに共有フォルダにエクスポートします。確認ダイアログには 2 つの選択肢があります: **暗号化してエクスポート**（デフォルト — 8 文字以上のパスフレーズを尋ね、AES-256-GCM で暗号化して `monadic-qdrant.tar.gz.enc` を書き出します。パスフレーズは復元できません）と **平文でエクスポート**（暗号化せずに `monadic-qdrant.tar.gz` を書き出します。書庫に保存した会話と PDF が平文で含まれることを強く警告）。エクスポートには[会話の履歴](web-interface.md#chat-history-panel)は含まれません。マシン外に出る可能性があるエクスポートは暗号化版を使ってください。ファイルは共有フォルダに書き出され、AI が実行するコードからも読めます。暗号化するか、平文で書き出したら共有フォルダの外へ移してください。

### Open メニュー

![開く メニュー](../assets/images/figures/menu-open.svg)

**コンソールを開く** <br />
Monadic Chatのコンソールを開きます。

**内部ブラウザで開く** <br />
Monadic Chatを、**ブラウザモード** の設定にかかわらず内部ブラウザのウィンドウで開きます。

**外部ブラウザで開く** <br />
Monadic Chatを、**ブラウザモード** の設定にかかわらず既定のWebブラウザで開きます。アドレス `http://localhost:4567` は、[アプリから開いたブラウザ](./web-interface.md#external-browser-mode)でだけ開けます。

**共有フォルダ** <br />
ホストコンピュータとDockerコンテナ間で共有されるフォルダーを開きます。共有フォルダはファイルのインポートやエクスポート、追加アプリの導入に使用します。フォルダ構成と各サブフォルダ（`apps`、`helpers`、`scripts`）の役割については[共有フォルダ](../docker-integration/shared-folder.md)を参照してください。

**設定フォルダを開く** <br />
Monadic Chatの設定ファイルが保存されているフォルダを開きます。このフォルダ内には下記のファイルが含まれます。

- `env`: 設定のファイル（設定ウィンドウで設定）
- `pysetup.sh`: Python環境をセットアップするスクリプト（オプション、ユーザー作成）
- `rbsetup.sh`: Ruby環境をセットアップするスクリプト（オプション、ユーザー作成）
- `models.json`: モデルの設定の上書き（オプション、ユーザー作成）。[設定](../reference/configuration.md)を参照
- `TTS_DICT.csv`: 音声合成の辞書。設定ウィンドウで辞書を指定すると、ここに写されます
- `compose.yml`: Docker Compose設定ファイル（ユーザーコンテナがあるときに生成）

**ログフォルダを開く** <br />
Monadic Chatのログファイルが保存されているフォルダを開きます。このフォルダ内には下記のファイルが含まれます。

- `docker_build.log`: Dockerビルドのログファイル（Python コンテナは `docker_build_python.log`）
- `docker_startup.log`: Docker起動のログファイル
- `server.log`: Monadic Chatのサーバーログファイル
- `command.log`: Monadic Chatのコマンド実行およびコード実行ログファイル

設定ウィンドウで **追加ログ** を有効にすると、`extra.log`が追加され、Monadic Chatの起動から終了までのチャットがストリーミングされるJSONオブジェクト単位で記録されます。デバッグ用です。

**Settings** <br />
Monadic Chatの設定ウィンドウを開きます。Webインターフェースのシステム設定画面とは別のものです。

### File メニュー

**Monadic Chatについて** <br />
アプリケーションのバージョン情報を表示します。

**アップデートを確認** <br />
アプリケーションの更新を確認します。新しい版があると、**ダウンロードしてインストール** のあるダイアログが表示されます。ダウンロードが終わったら、**今すぐ再起動** でインストールするか、**後で** を選びます。

**イメージ/コンテナ/データを削除** <br />
Monadic Chat の Docker イメージ、コンテナ、ボリューム（書庫のデータ）を削除します。`~/monadic` のファイルは残ります。

**アンインストール方法** <br />
お使いのOSに応じた完全なアンインストール手順を記載したオンラインドキュメントを開きます。

**Quit** <br />
アプリケーションを終了します。

## 設定パネル :id=settings-panel

変更は、サイドバーの下の **保存** で保存します（保存していない変更があるまま閉じると、保存するかを尋ねます）。設定ウィンドウはサイドバーからアクセスできる次のセクションに分かれています: **一般**、**システム**、**APIキー**、**音声・オーディオ**、**サービス**、**インストールオプション**、**アクション**、**Monadic Chatについて**。

### 一般

![設定：一般](../assets/images/figures/settings-general.svg)

**UI言語** <br />
コンソールと設定ウィンドウの表示言語を選択します。

**ブラウザモード** <br />
コンソールからMonadic Chatを開く際に使用するブラウザを選択します。"Internal Browser"は組み込みのElectronブラウザウィンドウを開き、"External Browser"はシステムのデフォルトWebブラウザを開きます。

**構文ハイライト テーマ** <br />
コードブロックでのシンタックスハイライトのテーマを選択します。デフォルトは`github-light`です。

**AI が使える情報源** <br />
**過去のチャット（会話の中で）**：オンのとき、頼まれたときや明らかに役立つときに AI が[過去のチャット](./web-interface.md#past-chats-for-the-ai)を検索して読みます。オフのときは、AI が会話の中で許可を求めることがあります。<br />
**書庫（会話の中で）**：オンのとき、頼まれたときや明らかに役立つときに AI が [書庫](../apps/knowledge-base.md) を参照し、読んだものは作業画面に表示されます。<br />
**Web 検索（会話の中で）**：オンのとき、検索するアプリでは、頼まれたときや最新の情報が要るときに AI が Web を検索します。検索語は会話の提供元に送られます（DeepSeek では、AI が読むページのアドレスも）。Cohere と Ollama では、キーを設定した Tavily に送られます。料金は、検索したサービスにそのキーでかかります。<br />
**Wikipedia（会話の中で）**：オンのとき、Wikipedia を使うアプリでは、頼まれたときや明らかに役立つときに AI が Wikipedia を検索して読みます。検索語と記事名は Wikipedia に送られます。<br />
**セカンドオピニオン（会話の中で）**：オンのとき、キーを設定したほかの提供元に回答を確かめてもらうことを AI が提案できます。返答の「この内容で送る」を押すまで何も送られません。会話の最近の文がその提供元に送られます。<br />
過去のチャットのほかは、いずれも既定はオンです。変更は、Monadic Chat を起動し直すと反映されます。

### システム

![設定：システム](../assets/images/figures/settings-system.svg)

**ログイン時に起動** <br />
コンピュータへのログイン時にMonadic Chatを自動的に起動します。

**メニューバーモード** <br />
コンソールウィンドウを表示する代わりに、メニューバーに常駐させます（macOS）。

**裏で届いた返事を通知** <br />
内部ブラウザのウィンドウを閉じると、ウィンドウは隠れ、会話はそのまま残ります。**ブラウザ** か、メニューバー（システムトレイ）のメニューの **Web UI を表示** で、ウィンドウが戻ります。閉じたときに作っていた返事は受け取り続け、届くと通知が出ます。通知を押しても、ウィンドウが戻ります。通知に会話の文は入りません。ウィンドウを隠すときに、音声入力と Live の会話を止め、音声の再生も止めます。隠れている間は音声を鳴らさず、マイクも使えません。会話を終えるときは、**Reset** を使うか、メニューバーのメニューで **Web UI を閉じる** を選ぶか、Monadic Chat を終了します。この設定をオフにすると、通知を出さずに隠します。

**追加ログ** <br />
詳しいログ情報を有効にするかどうかを選択します。有効にすると、APIリクエストとレスポンスの各レコードは項目名とテキストの長さが、返答とツールの結果は先頭の部分がログに記録されます。ログファイルは `~/monadic/log/extra.log` に保存されます。

### APIキー

![設定：APIキー](../assets/images/figures/settings-api-keys.svg)

使用したいプロバイダーのキーを入力します。アカウントを持っているものだけ設定すれば十分です。OpenAIのキーは対応範囲が広く、チャットモデルに加えて画像生成・Speech-to-Text・Text-to-Speechにも同じキーが使われるため、最初に用意する価値が最も高いキーです。

各キーで何が使えるようになるか、どのアプリで必須かは[設定](../reference/configuration.md#api-keys)を参照してください。

| 設定項目 | キーの取得先 |
| --- | --- |
| `OPENAI_API_KEY` | [platform.openai.com](https://platform.openai.com/docs/guides/authentication) |
| `ANTHROPIC_API_KEY` | [console.anthropic.com](https://console.anthropic.com) |
| `COHERE_API_KEY` | [dashboard.cohere.com](https://dashboard.cohere.com) |
| `GEMINI_API_KEY` | [ai.google.dev](https://ai.google.dev/) |
| `MISTRAL_API_KEY` | [console.mistral.ai](https://console.mistral.ai/) |
| `XAI_API_KEY` | [x.ai/api](https://x.ai/api) |
| `DEEPSEEK_API_KEY` | [platform.deepseek.com](https://platform.deepseek.com/) |
| `META_API_KEY` | [dev.meta.ai](https://dev.meta.ai/) |
| `ELEVENLABS_API_KEY` | [elevenlabs.io/developers](https://elevenlabs.io/developers) |
| `TAVILY_API_KEY` | [tavily.com](https://tavily.com/) |

キーや参照を囲む引用符は外されます。キーの下の**確認**を押すと、その欄のキーをその欄のプロバイダーに送り、受け付けられたかを表示します。モデルの一覧を持つプロバイダーでは、用途（会話・コード・画像生成など）ごとのプロバイダーの既定のモデルと、それがそのキーのモデル一覧にあるかも表示します。アプリが個別に指定しているモデルは表示されません。1Passwordの参照（`op://...`）で書いたキーは、確認のために1Passwordから読み出します。入力中のキーをそのまま確かめるので、保存する前にも確認でき、確認しても何も保存されません。`ELEVENLABS_API_KEY`と`TAVILY_API_KEY`はキーだけを確認します。

`TAVILY_API_KEY`だけは特定のプロバイダーに紐づきません。ネイティブ検索機能を持たないプロバイダーでのWeb検索に使われます — 対象プロバイダーは[プロバイダー機能概要の表](../basic-usage/basic-apps.md#provider-capabilities)を参照してください。

### 音声・オーディオ

![設定：音声・オーディオ](../assets/images/figures/settings-voice.svg)

**TTS辞書ファイルパス** <br />
Text-to-Speech辞書ファイルのパスを入力します。辞書ファイルはCSV形式で、置き換えられる文字列と音声合成に使用される文字列のカンマ区切りのエントリが含まれています（ヘッダ行は不要）。Text-to-Speechを使用する際、テキスト内の置き換えられる文字列は音声合成用の文字列に置き換えられます。

**自動TTS最大バイト数** <br />
自動音声読み上げ（post-completionモード）で読み上げるテキストの最大サイズ（バイト単位）を設定します（既定：500）。この上限を超えるテキストは一部のみ再生されるか、スキップされます。

?> Speech-to-Textモデルの選択は、この設定ウィンドウではなくWeb UI の音声パネルで行います。[音声パネル](./web-interface.md#speech-settings-panel)を参照してください。

### サービス

![設定：サービス](../assets/images/figures/settings-services.svg)

**MCPサーバーを有効化** <br />
Model Context Protocol（MCP）サーバーを有効にします。Monadic Chatのツールを外部のAIアシスタントから利用できるようになります。詳細は[MCP連携](../advanced-topics/mcp-integration.md)を参照してください。

**MCPサーバーポート** <br />
MCPサーバーが使用するネットワークポートです（デフォルト: `3100`）。他のサービスとポートが競合する場合のみ変更してください。

**MCPサーバーのトークン** <br />
MCPクライアントがすべてのリクエストに付けるトークンです。英数字と `- . _ ~ + / =` の32〜256文字、または1Passwordの参照を使います。**作成** で作り、**コピー** でクライアントの設定に写します。トークンがないとMCPサーバーは起動しません。

### インストールオプション

![設定：インストールオプション](../assets/images/figures/settings-install-options.svg)

Python コンテナにインストールするオプションパッケージを選択します: LaTeX、Pythonライブラリ（NLTK、spaCy、gensim、MediaPipe、Transformers）、JupyterLab、音楽分析（librosa、madmom）、システムツール（ImageMagick）。保存しても再ビルドは行われません。次回の起動時に**再ビルドして起動**が提示されるか、**アクション → Pythonコンテナをビルド** から手動で実行します。

同じパネルには、さらに 2 つのグループがあります。

- **名前の検出 — 追加言語**：英語のほかに伏せる名前を探す言語（ドイツ語、スペイン語、フランス語、イタリア語、日本語、オランダ語、ポルトガル語、中国語）。保存すると、再ビルドなしで反映されます。
- **書庫の品質パック (Docling)**：文書の取り込みの質を上げる extractor のコンテナと、その OCR の言語（英語、日本語、中国語、韓国語）をインストールします。[書庫](../apps/knowledge-base.md) を参照してください。

### アクション

![設定：アクション](../assets/images/figures/settings-actions.svg)

Docker の状態を表示し、アクション メニューの操作を提供します：開始、停止、再起動、コンテナのビルド（ビルドの前にコンテナを止める必要があります）、JupyterLab を開くことと停止（入れたとき）、ドキュメント DB のインポートとエクスポート。操作を実行すると、保存していない設定を先に保存します。

**ヘルプデータ** は、ヘルプデータ（AI が Monadic Chat のマニュアルとして読むドキュメント）がインストールされているかを表示し、インストール・更新・再インストールを行います。[ヘルプシステム](../advanced-topics/help-system.md)を参照してください。

### Monadic Chatについて

アプリケーションのバージョン、**アップデートを確認**、ホームページとソースコードへのリンクを表示します。
