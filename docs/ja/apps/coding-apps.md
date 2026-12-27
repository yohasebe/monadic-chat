# コーディング・ノートブックアプリ

コードを書いて実行するためのアプリです。コンテナの中での Python の実行、コーディングの支援、Jupyter Notebook の作成ができます。

## Code Interpreter

![Code Interpreter app icon](../assets/icons/code-interpreter.png ':size=40')

AI に Python のコードを書かせ、Python コンテナで実行させるアプリです。同じプロバイダーの [Chat](./chat-apps.md#chat) の道具も使えます。コードは実行ごとに、会話のフォルダの中の専用のフォルダ（`conversations/…/artifacts/`）で動きます。コードが作ったファイル（画像、ページ、表、音声）はそこに保存されて会話の横の[作業画面](../basic-usage/web-interface.md#work-screen)に表示され、会話にはそのパスが書かれます。AI にもそのパスが伝わるので、後のターンでそれらのファイルを参照できます。自分のファイル（スクリプトやデータ）を AI に渡すときは、共有フォルダに置き、メッセージの中でファイル名を伝えてください。

?> **注意：** Python コンテナには日本語のフォント（Noto Sans CJK JP）が入っていて、matplotlib はそれを使うように設定されているので、グラフの日本語は正しく表示されます。

Code Interpreter の対応プロバイダーは[モデル対応状況の表](../basic-usage/basic-apps.md#app-availability)を参照してください。


## Coding Assistant

![Coding Assistant app icon](../assets/icons/coding-assistant.png ':size=40')

ソフトウェア開発のためのアシスタントです。コードを書いて直し、共有フォルダのファイルを読み書きします。書いたコードは、解説と一緒に 1 つの Markdown の文書として会話の横の[作業画面](../basic-usage/web-interface.md#work-screen)に表示され、いちばん新しい版が表示されます。前の版はそれを書いたターンとともに残ります（**版** で一覧できます）。会話には、コードが何をするか、何を変えたかが書かれます。

**主な機能：**
- コードの生成と編集
- 共有フォルダのファイルの読み書き（上書きと追記）
- フォルダの中のファイルの一覧
- OpenAI 版と xAI（Grok）版では、大きなコーディングの作業を、同じプロバイダーのコード生成モデルに任せます

?> **注意：** Code Interpreter は Python のコードを実行します。Coding Assistant はコードを書き、ファイルを扱いますが、コードは実行しません。

Coding Assistant の対応プロバイダーは[モデル対応状況の表](../basic-usage/basic-apps.md#app-availability)を参照してください。


## Jupyter Notebook :id=jupyter-notebook

![Jupyter Notebook app icon](../assets/icons/jupyter-notebook.png ':size=40')

AI に Jupyter のノートブックを作らせて実行し、いくつものターンにわたって、頼んだとおりに直させるアプリです。同じプロバイダーの [Chat](./chat-apps.md#chat) の道具も使えます。コードは、許可を尋ねずに Python コンテナで実行されます。ノートブックは会話のフォルダ（`conversations/…/work/`）に保存され、結果と一緒に[作業画面](../basic-usage/web-interface.md#work-screen)に表示されます。セルは、そこに出ている番号で指せます。自分のノートブックは、AI が読むだけで、変更も実行もしません。

?> JupyterLab は、ページからノートブックを開いたときや、コンソールの **アクション** メニューの **JupyterLab を開く** を選んだときに起動します。**JupyterLabを停止** で止まります。[JupyterLab](../docker-integration/jupyterlab.md) を参照してください。

![アクション メニュー](../assets/images/figures/menu-actions.svg)

Jupyter Notebook の対応プロバイダーは[モデル対応状況の表](../basic-usage/basic-apps.md#app-availability)を参照してください。
