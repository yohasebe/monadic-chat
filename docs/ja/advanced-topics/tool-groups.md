# ツールグループ

## 概要

ツールグループは、いくつものアプリで共有する、関連するツールのまとまりです。アプリは `import_shared_tools` でグループを取り込み、アプリの説明に、使っているグループが表示されます。

## ツールグループのバッジ

アプリの説明の欄に、ツールグループがバッジで表示されます。行は最大で 3 つです。

- **Tools (Always)**：最初からツールがモデルに送られるグループ
- **Tools (Conditional)**：モデルが `request_tool` で求めるまで隠れているグループ
- **Capabilities**：Web 検索や書庫など、アプリの機能

ツールの 2 行は最初は閉じていて、グループの数を示します。行の見出しをクリックすると開閉します。

バッジには、グループのアイコンと名前が表示されます。バッジにポインターを重ねると、説明とツールの数が表示されます。条件を満たしていない `conditional` のグループは表示されません。

## 利用可能なツールグループ

下のアプリの一覧は、それぞれのグループを取り込んでいる組み込みのアプリです。

### 条件のないグループ

#### Jupyter Operations（12 ツール）
- Jupyter のノートブックを作り、管理する
- ノートブックにセルを加える
- JupyterLab でコードを実行する
- ノートブックの一覧と内容を取得する

**使っているアプリ**：Jupyter Notebook

#### Notebooks（2 ツール）
- 文章とコードのセルを持つ Jupyter のノートブックを会話の作業フォルダに作り、実行する
- その会話で作ったノートブックのセルを変え、もう一度実行する

実行のたびに、会話の Python の環境で新しいカーネルを起動し、セルを上から実行して、最初にエラーになったセルで止まります。ノートブックは、セルの結果と一緒に作業画面に表示されます。利用者が持ち込んだノートブックは読むだけで、変更も実行もしません。

**使っているアプリ**：Chat と、Chat を土台にしたアプリ。会話の中で利用者がコードの実行を許可したとき

#### Python Execution（4 ツール）
- Python コンテナで Python のコードを実行する
- Python の環境とパッケージを確かめる
- Python のライブラリをインストールする

実行の 1 回ずつを、作業画面のターミナルのタブに表示します。

**使っているアプリ**：Code Interpreter、Jupyter Notebook、Math Tutor、Research Assistant。Chat と Coding Assistant は会話の中で利用者が許可したとき（`desk` で `terminal false` としないかぎり）

#### File Operations（3 ツール）
- 会話のファイルや、共有フォルダに置いたファイルを読む
- 会話の作業フォルダ（`conversations/…/work/`）のファイルに書き込む・追記する（AI がほかの場所を指定しても作業フォルダに保存し、保存したパスを結果で返します）
- 会話の作業フォルダや、共有フォルダに作ったフォルダの一覧を得る

これらの道具は、ほかの会話のフォルダを読むことも書くことも一覧を得ることもしません。

**使っているアプリ**：すべてのアプリに自動で加わります。

#### File Reading（3 ツール）
- 共有フォルダのテキストファイルを読む
- PDF のファイルからテキストを取り出す
- Office の文書（Word、Excel、PowerPoint）からテキストを取り出す

**使っているアプリ**：Code Interpreter、Jupyter Notebook、Research Assistant

#### Planning（1 ツール）
- いくつもの手順がある作業の計画を示す
- 作業を始める前に、計画を利用者に見せて承認を得る

**使っているアプリ**：ツールを使うアプリの多く。たとえば Code Interpreter、Coding Assistant、Research Assistant、Jupyter Notebook、AutoForge（OpenAI、Grok）

#### Parallel Python Execution（1 ツール）
- 互いに独立した 2〜5 個の Python のコードを並行して実行する
- それぞれのコードは別のプロセスで動き、結果はまとめて集められる
- 実行中は、進み具合が一時的なカードに表示される

**使っているアプリ**：Code Interpreter

#### Parallel Dispatch（1 ツール）
- 互いに独立した 2〜5 個の小さな作業を、別々の API の呼び出しで並行して実行する
- それぞれのサブエージェントはテキストだけの呼び出しで動き、結果は集められてまとめられる
- 呼び出しが求め、会話が検索してよいとき（設定の **AI が使える情報源** と、アプリの `websearch true`）、サブエージェントも Web を検索する。検索にはプロバイダー自身の検索を使い、それがないプロバイダーでは Tavily API を使う。[プロバイダー機能の表](../basic-usage/basic-apps.md#provider-capabilities)を参照
- 実行中は、進み具合が一時的なカードに表示される

**使っているアプリ**：Research Assistant

#### Verification（1 ツール）
- 利用者に示す前に、作業を確かめた結果を記録する
- 状態：passed、issues found、fixed
- 状態が passed か fixed になるか、3 回試すと、ツールの繰り返しが止まる
- 実行中は、状態が一時的なカードに表示される

**使っているアプリ**：Code Interpreter、Jupyter Notebook、AutoForge（OpenAI、Grok）

#### App Creation（3 ツール）
- Monadic Chat のアプリの一覧を得る
- アプリの詳しい情報を得る
- アプリのひな形のファイルを作る

**使っているアプリ**：組み込みのアプリにはありません。独自のアプリで `import_shared_tools` か `reachable_skills` を使えば使えます

#### Session Context（4 ツール）
- 会話の文脈（話題、人物、メモ）を取得・更新・消去する
- 文脈から特定の項目を取り除く
- 文脈は会話のフォルダにページとして保たれる。[状態ノート](./monadic-mode.md#state-notes)を参照

**使っているアプリ**：Chat

### 条件のあるグループ

#### Video Analysis（1 ツール）
**必要なもの**：OpenAI、Anthropic、Gemini、xAI のどれかで動くアプリと、そのプロバイダーの API キー

- マルチモーダルのモデルで動画の内容を分析する
- フレームから動画を説明する
- フレームはアプリ自身のプロバイダーにだけ送られる。そのプロバイダーに音声認識があれば（OpenAI、Gemini、xAI）、音声も文字に起こされる。なければ、音声は文字に起こしていないと説明に書かれる

**使っているアプリ**：これを取り込んだアプリ（組み込みのアプリにはない）

#### Web Search（4 ツール）
**必要なもの**：`TAVILY_API_KEY`

- Tavily で Web を検索し、ページを取得する（引用付き）
- URL の内容を取得し、共有フォルダに保存する（公開のアドレスからだけ、直接つないで取得する。この取得はプロキシの設定を使わない）

このグループの検索のツールは、Tavily を通して結果を返します。プロバイダー自身の Web 検索は、設定の **AI が使える情報源** が Web 検索を許している間に使われる別の機能で、このグループがなくても使えます。[プロバイダー機能の表](../basic-usage/basic-apps.md#provider-capabilities)を参照してください。`TAVILY_API_KEY` がないときは、このグループの検索のツールは結果を返しません。

**使う所**：MCP サーバーの `monadic_agent` ツールと、このグループを取り込んだユーザー定義のアプリ

#### Audio Transcription（1 ツール）
**必要なもの**：OpenAI、Gemini、xAI のどれかで動くアプリと、そのプロバイダーの API キー

- 音声認識で音声のファイルを文字に起こす
- 音声はアプリ自身のプロバイダーにだけ送られる。ほかのプロバイダーのアプリには、このツールはない

**使っているアプリ**：これを取り込んだアプリ（組み込みのアプリにはない）

#### Image Analysis（1 ツール）
**必要なもの**：OpenAI、Anthropic、Gemini、xAI、Mistral、Cohere、DeepSeek のどれかで動くアプリと、そのプロバイダーの API キー

- モデルの画像を読む能力で、画像のファイルの内容を説明する
- 画像はアプリ自身のプロバイダーにだけ送られる

**使っているアプリ**：Code Interpreter、Research Assistant

#### Library Search（1 ツール）
**必要なもの**：書庫（Qdrant と embeddings のコンテナ）

- 問い合わせに関係する部分を書庫から探す
- もとの会話や文書へのリンクの付いた引用とともに、該当する部分を返す

**使っているアプリ**：書庫を検索できるアプリに加わります。設定の **AI が使える情報源** が許している間に使われます

#### Manual（2 ツール）
**必要なもの**：設定ウィンドウの **アクション** にある **ヘルプデータ** からインストールしたヘルプデータ（Qdrant と embeddings のコンテナ）

- Monadic Chat のマニュアルを検索する。一致したページの断片を、それぞれのリンクとともに返す
- マニュアルのページを、パスで指定して少しずつ読む
- このコンピューターの上で読み、外には何も送らない。ヘルプデータがインストールされていないときは、インストールのしかたを返す

**使っているアプリ**：すべてのアプリ。ただし `desk` で `help false` としたアプリを除く（Voice Interpreter）。[アプリでのマニュアルと Wikipedia](../basic-usage/basic-apps.md#manual-and-wikipedia) を参照

#### Wikipedia（2 ツール）
**必要なもの**：設定の **AI が使える情報源** で **Wikipedia（会話の中で）** がオンであること

- 言語版を指定して Wikipedia を検索する（指定がなければ英語版）
- 記事を、書式のない文として少しずつ読む
- 検索語と記事名は Wikipedia に送られる

**使っているアプリ**：すべてのアプリ。ただし `desk` で `wikipedia false` としたアプリを除く（Voice Interpreter）

#### ブラウザー（4 ツール）
**必要なもの**：作業画面（Selenium と Python のコンテナ。ページを開くときに起動します）

- 作業画面のブラウザーで Web ページを開く
- リンクを文字で押す。ボタンは、利用者が返答の「この操作を許可」を押したときだけ押す
- ページをスクロールし、履歴で戻る・進む
- ローカルやプライベートなネットワークのページは、開くことも押すこともしない

**使っているアプリ**：すべてのアプリ。ただし `desk` で `browser :look` または `browser :off` としたアプリを除く（Voice Interpreter は `:look`）。[ブラウザー](../basic-usage/ai-tools.md#browser)を参照

#### Media（1 ツール）
**必要なもの**：OpenAI、Anthropic、Gemini、xAI のどれかで動くアプリと、そのプロバイダーの API キー

- 利用者が作業画面に置いた動画や音声のファイルを、項目の ID で指定して分析する
- 動画はフレームから説明し、話し声を文字に起こす。音声のファイルは文字に起こす。文字起こしはプロバイダー自身の音声認識だけで行う（Anthropic ではしない）
- ファイルはアプリ自身のプロバイダーにだけ送られる。[動画と音声](../basic-usage/ai-tools.md#video-audio)を参照

**使っているアプリ**：これらのプロバイダーのすべてのアプリ。ただし `desk` で `media false` か `files false` としたアプリを除く（Voice Interpreter、Language Practice、Live Conversation は `media false`）

#### Music Features（1 ツール）
**必要なもの**：OpenAI、Anthropic、Gemini、xAI のどれかの Chat。Music Analysis パッケージ付きでビルドした Python コンテナ（ファイルを計測するときに起動します）

- 作業画面の音声や MIDI のファイルを項目の ID で指定し、テンポ、調、拍子、和音、区切りを Python コンテナで計測する。ファイルはこのコンピューターに残り、計測した値がモデルに渡る
- 利用者がこれらの特徴を尋ねたときに `request_tool("music_features")` で開く

**使っているアプリ**：これらのプロバイダーの Chat。ただし `desk` で `media false` か `files false` としたアプリを除く。[動画と音声](../basic-usage/ai-tools.md#video-audio)を参照

#### Music Examples（4 ツール）
**必要なもの**：OpenAI、Anthropic、Gemini、xAI のどれかの Chat。Python コンテナ（楽譜を頼んだときに起動します）

- 和音、音階、音程、和音の進行を ABC 記法の楽譜として書き、会話のフォルダーに置いて作業画面に表示する。作業画面が楽譜を描き、再生する。楽譜は Python コンテナで書かれ、作るためにプロバイダーへ送られるものはない
- ツールにある知識：和音の名前、17 の音階、17 の音程、6 つのボイシング、楽器。引数の選択肢として持つ
- 利用者が聞きたいと頼んだときに `request_tool("music_examples")` で開く

**使っているアプリ**：これらのプロバイダーの Chat。ただし `desk` で `media false` か `files false` としたアプリを除く。Music Tutor では最初から開いている。[和音・音階・伴奏](../basic-usage/ai-tools.md#scores)を参照

#### Backing Track（1 ツール）
**必要なもの**：OpenAI、Anthropic、Gemini、xAI のどれかの Chat。Python コンテナ（楽譜を頼んだときに起動します）

- 和音の進行の伴奏（和音とベース。頼まれればメロディ付き）を楽譜として書き、上と同じように置いて表示する
- ツールにある知識：伴奏の 5 つのスタイルと、メロディの 5 つのスタイルとそれぞれの響き。メロディは、和音の構成音と音階から生成器が書く
- 利用者が伴奏や、和音に乗せるメロディを頼んだときに `request_tool("backing_track")` で開く

**使っているアプリ**：これらのプロバイダーの Chat。ただし `desk` で `media false` か `files false` としたアプリを除く。Music Tutor では最初から開いている。[和音・音階・伴奏](../basic-usage/ai-tools.md#scores)を参照

#### Music Critique（1 ツール）
**必要なもの**：Gemini の Chat と、Gemini の API キー

- 利用者が作業画面に置いた録音を項目の ID で指定して Gemini に送り、音楽と演奏の講評を得る
- 1 回の呼び出しで Gemini に頼むのは 1 回。同じ会話で同じ録音と観点について作った講評は、頼まずにそのまま返す
- 利用者が講評を頼んだときに `request_tool("music_critique")` で開く

**使っているアプリ**：Gemini の Chat。ただし `desk` で `media false` か `files false` としたアプリを除く。[動画と音声](../basic-usage/ai-tools.md#video-audio)を参照

#### Image Creation（2 ツール）
**必要なもの**：OpenAI、Gemini、xAI、Meta の Chat

- 説明から、その Chat のプロバイダーの画像のモデルに新しい画像を 1 枚作らせ、作業画面に表示する
- 画像のモデルと、プロバイダーごとの指定を受け取る：サイズ、品質、背景、形式、圧縮（OpenAI）、縦横比と解像度（Gemini）、縦横比と品質（xAI）、サイズ（Meta）
- 作業画面の画像の項目（または画像の上に描いたホワイトボード）を、説明のとおりに変えた新しい画像を 1 枚、同じモデルに作らせる。その項目の画像が、挙げたほかの項目の画像と一緒に送られ（OpenAI は合わせて 16 枚、Gemini は 14 枚、xAI は 5 枚、Meta は 10 枚まで）、項目はそのまま残る
- 1 回の呼び出しで送る要求は 1 つ。失敗した要求は、そのモデルにも別のモデルにも送り直さない
- 利用者が絵を頼んだとき、または作業画面の絵を変えるよう頼んだときに、OpenAI では `request_tool("image_creation")`、Gemini では `request_tool("image_creation_gemini")`、xAI では `request_tool("image_creation_xai")`、Meta では `request_tool("image_creation_meta")` で開く

**使っているアプリ**：OpenAI、Gemini、xAI、Meta の Chat。ただし `desk` で `files false` としたアプリを除く。[画像](../basic-usage/ai-tools.md#images)を参照

#### Video Creation（1 ツール）
**必要なもの**：Gemini、xAI、Meta のアプリ

- 説明から、または説明と作業画面の画像の項目 1 つから、そのアプリのプロバイダーの動画のモデルに新しい動画を 1 本作らせ、作業画面に表示する
- 縦横比と長さ（秒）を受け取る。xAI では解像度も受け取る
- 1 回の呼び出しで送る要求は 1 つ。失敗した要求は送り直さない
- 利用者が動画を頼んだときに、Gemini では `request_tool("video_creation_gemini")`、xAI では `request_tool("video_creation_xai")`、Meta では `request_tool("video_creation_meta")` で開く

**使っているアプリ**：Gemini、xAI、Meta の Chat。ただし `desk` で `files false` としたアプリを除く。[動画と音楽](../basic-usage/ai-tools.md#videos-music)を参照

#### Music Creation（1 ツール）
**必要なもの**：Gemini のアプリ

- 説明から、Google の音楽のモデルに新しい曲を 1 つ（歌のある曲か、短い器楽）作らせ、歌詞と一緒に作業画面に表示する
- 作業画面の画像の項目を 10 個まで受け取り、その雰囲気を曲に反映させる
- 1 回の呼び出しで送る要求は 1 つ。失敗した要求は送り直さない
- 利用者が音楽を頼んだときに `request_tool("music_creation_gemini")` で開く

**使っているアプリ**：Gemini の Chat。ただし `desk` で `files false` としたアプリを除く。[動画と音楽](../basic-usage/ai-tools.md#videos-music)を参照

#### Speech File（1 ツール）
**必要なもの**：OpenAI の Chat

- 作業画面の `.txt` か `.md` のファイルを、OpenAI の音声のモデルに読み上げさせて 1 つの MP3 ファイルにし、作業画面に表示する
- 文は、いくつかの部分に分けて音声のモデルに送る。1 つの部分を頼むのは 1 回で、最初に読まれなかった部分で止まり、ファイルは作らない
- 利用者が文の音声ファイルを頼んだときに `request_tool("speech_file")` で開く

**使っているアプリ**：OpenAI の Chat。ただし `desk` で `files false` としたアプリを除く。[読み上げのファイル](../basic-usage/ai-tools.md#speech-files)を参照

#### Draw.io（1 ツール）
**必要なもの**：OpenAI、Anthropic、Gemini、xAI のどれかの Chat

- draw.io の図の XML を確かめて直し、会話のフォルダに `.drawio` のファイルとして残して、作業画面に表示する
- 利用者が編集できる図を頼んだときに `request_tool("drawio")` で開く。XML の書き方はツールの説明にあり、グループを開いた後にだけ送られる

**使っているアプリ**：これらのプロバイダーの Chat。ただし `desk` で `diagrams false` か `files false` としたアプリを除く。[図](../basic-usage/ai-tools.md#diagrams)を参照

#### Mermaid（1 ツール）
**必要なもの**：OpenAI、Anthropic、Gemini、xAI のどれかの Chat。Selenium と Python のコンテナ（図を確かめるときに起動します）

- Mermaid のコードをブラウザーで描いて確かめる。描けたら、会話のフォルダに `.mmd` のファイルとして残して、作業画面に表示する。モデルには描いた図の画像を渡す
- 利用者が図を頼んだときに `request_tool("mermaid")` で開く。コードの書き方はツールの説明にあり、グループを開いた後にだけ送られる

**使っているアプリ**：これらのプロバイダーの Chat。ただし `desk` で `diagrams false` か `files false` としたアプリを除く。[図](../basic-usage/ai-tools.md#diagrams)を参照

#### Syntax Tree（1 ツール）
**必要なもの**：OpenAI か Anthropic の Chat

- 文の統語樹の括弧の記法を確かめ、RSyntaxTree で SVG のファイルとして会話のフォルダに描き、作業画面に表示する。求められたときは LaTeX（forest）のソースも残す
- 利用者が統語樹を頼んだときに `request_tool("syntax_tree")` で開く。記法はツールの説明にあり、グループを開いた後にだけ送られる

**使っているアプリ**：これらのプロバイダーの Chat。ただし `desk` で `diagrams false` か `files false` としたアプリを除く。[図](../basic-usage/ai-tools.md#diagrams)を参照

#### TikZ（1 ツール）
**必要なもの**：OpenAI か Anthropic の Chat。LaTeX 付きでビルドした Python コンテナ（図をコンパイルするときに起動します）

- TikZ のコードを Python コンテナでコンパイルし、SVG と LaTeX のソースを会話のフォルダに残して、SVG を作業画面に表示する
- 利用者がそのような図を頼んだときに `request_tool("tikz")` で開く。コードの書き方はツールの説明にあり、グループを開いた後にだけ送られる

**使っているアプリ**：これらのプロバイダーの Chat。ただし `desk` で `diagrams false` か `files false` としたアプリを除く。[図](../basic-usage/ai-tools.md#diagrams)を参照

プロバイダーにない能力（画像、動画、音声の入力）が要るグループは、そのプロバイダーのアプリには加わりません。

## ツールの利用可否について

### 一部のツールが利用できない理由

1. **コンテナ**：Docker のコンテナ（Selenium、Python）が要るツールがあります
2. **API キー**：特定の API キーが要るツールがあります
3. **プロバイダーの能力**：画像、動画、音声の入力が要るツールがあります

### エラーメッセージ

ツールを実行できないときは、エラーのメッセージに、何が足りないか（たとえば "Selenium container is not running"）と、どう直すか（たとえば、コンテナの起動を待つ、Selenium のイメージがなければ **アクション → すべてビルド** を実行する）が書かれます。

## ツールグループを使ったアプリの作成

MDSL で独自のアプリを作るときは、ツールを 1 つずつ定義する代わりに、ツールグループを取り込めます。[Monadic DSL](monadic_dsl.md) を参照してください。

### 例

```ruby
app "MyCustomAppOpenAI" do
  llm do
    provider "openai"
    model "<model-id>"
  end

  # Import Python execution tools
  import_shared_tools :python_execution, visibility: "always"

  # Import web search tools (hidden until the model asks for them)
  import_shared_tools :web_search_tools, visibility: "conditional"
end
```

visibility の既定は `"conditional"` です。

## 動的スキル（reachable_skills）

アプリは、使うかもしれないツールをすべて宣言する必要はありません。`reachable_skills` で、会話の途中で使えるようになるツールグループを宣言できます。モデルが必要とするまで、ツールは隠れています。

しくみ：

1. 隠れているグループは、短いメニュー（グループごとの名前と 1 行の説明）としてモデルに示されます。
2. モデルはグループが必要になると、名前で求めます（`request_tool("web_search_tools")`）。
3. グループ全体が使えるようになり、そのツールは会話の終わりまで使えます。コードを実行するグループ（`python_execution`、`parallel_python_execution`、`notebooks`）は、尋ねる返答で利用者が許可したときだけ開きます。

```ruby
app "MyAssistantOpenAI" do
  llm do
    provider "openai"
    model "<model-id>"
  end

  # Groups the app can reach for when the conversation calls for them.
  reachable_skills :web_search_tools, :image_analysis

  # Or reach for the curated pool of safe groups in one line:
  # reachable_skills :safe
end
```

`reachable_skills :group_a, :group_b` は、それぞれのグループを `import_shared_tools :group_a, visibility: "conditional"` で取り込むのと同じです。`reachable_skills :safe` は、Web Search、File Reading、Image Analysis、Video Analysis、Audio Transcription、Session Context、Verification、Planning に展開されます。どれもファイルを書きません。Session Context は会話自身のメモを変えます。

使えるようになったスキルは、セッションを書き出すと保存され、読み込むと元に戻るので、保存した会話は同じツールで続けられます。

## トラブルシューティング

### ツールグループが利用できないままの場合

必要なコンテナが起動した後も、ツールグループが使えないままのとき：

1. **Web の画面を再読み込みする**：使えるかどうかは、アプリの一覧を作るときに確かめられます
2. **Monadic Chat を再起動する**：Stop してから Start します
3. **コンテナを確かめる**：`docker ps` を実行するか、コンソールのパネルのメッセージを読みます
4. **ログを確かめる**：コンテナのログに、起動しなかった理由が出ていることがあります

### ツールが期待通りに動作しない場合

ツールは使えるのに、うまく動かないとき：

1. **共有フォルダを確かめる**：ファイルを読めるか確かめます
2. **API キーを確かめる**：有効で、残高があるか確かめます
3. **コンテナのログを確かめる**：コンテナの出力にエラーがないか見ます
4. **Monadic Chat を再起動する**

## 関連ドキュメント

- [Monadic DSL](monadic_dsl.md) - 独自のアプリの作成
- [Docker 統合](../docker-integration/basic-architecture.md) - コンテナの管理
- [共有フォルダ](../docker-integration/shared-folder.md) - ファイルの操作
