# MCP (Model Context Protocol) 統合

## 概要

Monadic Chat は **Monadic Conduit** と呼ばれる Model Context Protocol (MCP) サーバーを提供します。これにより、MCP 対応クライアントやエージェント型 CLI ツールから、Monadic Chat の能力（マルチプロバイダーのモデルアクセス、ローカル書庫、音声・画像・動画の解析、音声・画像・動画・音楽の生成）を、標準的な JSON-RPC 2.0 インターフェイス経由で利用できます。

Conduit は `monadic_*` 名前空間に、小さく安定したケイパビリティツール群を公開します。各アプリの個別ツールを再公開するのではなく、再利用可能な構成要素を提供し、オーケストレーションは呼び出し側クライアントに委ねます。Conduit はユーザー自身の API キーを使い、ローカルで動作し、データを手元に保持します。プロバイダーのトークンを消費するツールはすべてトークン予算でゲートされます。

## 設定

`~/monadic/config/env` に以下を追加して MCP サーバーを有効化します。

```bash
MCP_SERVER_ENABLED=true
MCP_SERVER_PORT=3100
MCP_SERVER_TOKEN=<あなたのトークン>

# 任意: プロバイダー消費系ツールのトークン予算上限（既定 1,000,000）
CONDUIT_TOKEN_BUDGET=1000000
```

パッケージ版アプリでは、サーバーは Ruby コンテナの中で動き、ポート 3100 はホストのループバック（`127.0.0.1`）にだけ公開されます。公開するポートは Ruby コンテナの `compose.yml` で決まっているので、パッケージ版アプリでは `MCP_SERVER_PORT` を 3100 のままにしてください。開発モード（`rake server:debug`）では、サーバーはホストの上で直接動き、`MCP_SERVER_PORT` を使います。

MCP クライアントは、`MCP_SERVER_TOKEN` のトークンをすべてのリクエストに付けます。英数字と `- . _ ~ + / =` の 32〜256 文字、または 1Password の参照を使います（クライアントには、参照ではなくトークンそのものを設定します）。**設定** → **サービス** の **作成** で作れます。トークンがないとサーバーは起動しません。変更は、次に Monadic Chat を起動したときから有効です。

## プロトコルの詳細

- **バージョン**: 2025-06-18
- **トランスポート**: HTTP (JSON-RPC 2.0)
- **エンドポイント**: `http://localhost:3100/mcp`
- **ヘルスチェック**: `http://localhost:3100/health`
- **認可**: すべてのリクエストに `Authorization: Bearer <あなたのトークン>`（ヘルスチェックも含む）
- **サーバー名**: monadic-chat

## stdio クライアントからの接続

HTTP（streamable-HTTP）MCP に対応するクライアントは、`http://localhost:3100/mcp` に直接接続できます。クライアントにヘッダー `Authorization: Bearer <あなたのトークン>` を設定します。

一部の MCP クライアントは **stdio** トランスポートしか話せません（サブプロセスを起動し、stdin/stdout で JSON-RPC をやり取りする方式）。そうしたクライアントでも Conduit を使えるよう、stdio を HTTP エンドポイントへ中継するブリッジスクリプト `mcp_stdio_bridge.rb`（Ruby サービスの `scripts/` 配下に同梱）を提供しています。

クライアントには **コマンド起動型（stdio）の MCP サーバー**として登録します。登録の正確な構文はクライアントごとに異なるため、各 MCP クライアントのドキュメントを参照してください。ホストの Ruby で実行するコマンドは次のとおりです:

```bash
ruby /path/to/mcp_stdio_bridge.rb
```

クライアントには、そのコマンドの環境変数 `MCP_SERVER_TOKEN` としてトークンを渡します。ブリッジはすべてのリクエストにそれを付けます。

このブリッジは Ruby 標準ライブラリのみを使用し、`MCP_SERVER_HOST` / `MCP_SERVER_PORT` を参照します。トークンは、同じコンピューターのサーバー（`127.0.0.1` または `localhost`）にだけ送ります。MCP サーバーを有効化した状態で Monadic アプリが起動している必要があります。

## ケイパビリティ一覧

Conduit は以下の `monadic_*` ツールを公開します。各ツールの完全な入力スキーマは `tools/list` で取得できます。

**インスペクション（読み取り専用・無料）**
- `monadic_status` — バックエンド情報、プロバイダー設定状況、依存コンテナの稼働状況、現在のトークン予算
- `monadic_list_models` — プロバイダー・モデルとその能力（コンテキスト長、ビジョン、ツール利用など）

**クエリ**
- `monadic_query` — 単一プロバイダーへの文脈付きクエリ（書庫グラウンディングとプライバシーマスキングを任意で利用可能）
- `monadic_parallel_query` — **生成**: 同一プロンプトを複数プロバイダーへ並列送信し、独立した複数の回答を比較
- `monadic_second_opinion` — **採点**: 既にある回答を 1 つ以上のプロバイダーに採点（1〜10）・批評させて検証
- `monadic_confidence` — **合意による信頼度評価**: 質問を複数の異なるプロバイダーへ送り、独立した回答がどれだけ一致するかを判定。信頼度（high/medium/low）、一致点と相違点、推奨アクション（trust/verify/escalate）を返す。送り先は、キーのあるプロバイダーから最大 3 つが選ばれ、Meta は最後の候補。自分で選ぶときは `providers` で指定する

**書庫**（Web の画面と同じ [書庫](../apps/knowledge-base.md)）
- `monadic_search_library` — 書庫に対する意味検索
- `monadic_list_library` — 書庫の項目の一覧
- `monadic_import_library` — テキスト、または共有フォルダのファイル（PDF、Markdown、Word、Excel、PowerPoint、ソースコード）を項目として取り込み

これらの道具は、すべての項目を読みます。チャットの道具 `monadic_query`・`monadic_parallel_query`・`monadic_confidence` は、`library` 引数を渡したとき（値は `all` など何でもかまいません）だけ書庫を使い、すべての項目を探します。検索は手元で行い、見つかった文章を質問と一緒にプロバイダーへ送ります。引数を渡さなければ、書庫のものは何も送りません。

**解析（入力）**
- `monadic_analyze_image` — 画像の説明・質問応答
- `monadic_transcribe_audio` — 音声の文字起こし（STT）
- `monadic_analyze_audio` — 音声の定性的解析（例: 音楽批評）
- `monadic_analyze_video` — 動画のフレーム抽出・ビジョン解析・音声文字起こし

**生成（出力は共有フォルダ `~/monadic/data` の `mcp/` の下に、一回ずつ別のフォルダで保存。結果で保存したパスを返す）**
- `monadic_speak` — テキスト読み上げ（TTS）
- `monadic_generate_code` — 指定したプロバイダー（`openai`、`anthropic`、`xai`）のコードエージェントによるコード生成
- `monadic_generate_image` — 画像生成
- `monadic_generate_video` — 動画生成（text-to-video / image-to-video）
- `monadic_generate_music` — 音楽生成

**自律エージェント**
- `monadic_agent` — 読み取り専用ツールを使って検索・読解・推論しながらタスクを遂行し、自己完結した最終回答を書く、有界なツール使用エージェント

**バックグラウンドジョブ**
- `monadic_submit` — 別のツールをバックグラウンドジョブとして実行し、ジョブ ID を即座に返す
- `monadic_poll` — ジョブの状態・進捗・結果を確認
- `monadic_cancel` — 実行中のジョブをキャンセル
- `monadic_jobs` — 既知のジョブを一覧表示

## 利用可能なメソッド

### セッションの初期化
```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "method": "initialize",
  "params": {
    "clientInfo": {
      "name": "your-client",
      "version": "1.0.0"
    }
  }
}
```

### 利用可能なツールの一覧
```json
{
  "jsonrpc": "2.0",
  "id": 2,
  "method": "tools/list",
  "params": {}
}
```

### ツールの呼び出し
```json
{
  "jsonrpc": "2.0",
  "id": 3,
  "method": "tools/call",
  "params": {
    "name": "monadic_query",
    "arguments": {
      "provider": "openai",
      "message": "相対性理論を一文で要約してください。"
    }
  }
}
```

ツールの結果は、人間が読める `content` テキストと、機械可読な `structuredContent` オブジェクトの両方で返されます。

## コスト制御

プロバイダーを呼び出すツールは、Conduit が管理する共有予算に対してトークンを消費します。プラットフォームは呼び出しの**前**に推定コストを確保し、予算を超える場合は呼び出しを拒否します。これにより、暴走したクライアントを信頼せずに停止できます。残予算は `monadic_status` で報告され、各消費系ツールの結果にも含まれます。上限は `CONDUIT_TOKEN_BUDGET` で設定し、サーバー再起動時にリセットされます。書庫系ツールはローカルの埋め込みモデルを使うため、予算ゲートの対象外です。

`monadic_agent` ツールは、トークン予算に加えてツール呼び出し回数の上限と実時間（wall-clock）の上限（既定300秒、`CONDUIT_AGENT_WALL_CLOCK` で設定可能）でも制限されるため、1回のエージェント実行が無限にループしたり停止したりすることはありません。

## バックグラウンドジョブ

時間のかかるツールは、バックグラウンドのジョブとしてだけ実行できます：`monadic_generate_code`、`monadic_generate_image`、`monadic_generate_video`、`monadic_generate_music`、`monadic_analyze_video`、`monadic_agent`。直接呼び出すと、`monadic_submit` を使うよう伝えるメッセージとともに `success: false` を返します。`monadic_submit` でツールを投入し、返されたジョブ ID を `monadic_poll` に渡して、状態・定期的な進捗・最終結果を読み取ります。実行中のジョブは `monadic_cancel` で停止できます。同時に実行できるジョブは 3 つまでです。必須の引数が無いか空のジョブは、`monadic_submit` が実行の前に Invalid params のエラーで受け付けません。

```json
{
  "jsonrpc": "2.0",
  "id": 4,
  "method": "tools/call",
  "params": {
    "name": "monadic_submit",
    "arguments": {
      "tool": "monadic_generate_image",
      "arguments": { "prompt": "a watercolor fox" }
    }
  }
}
```

## クライアント実装例

最小構成の Ruby クライアント例:

```ruby
require 'net/http'
require 'json'

class MCPClient
  def initialize(url = "http://localhost:3100/mcp")
    @url = url
    @id = 0
  end

  def call_method(method, params = {})
    @id += 1
    request = {
      "jsonrpc" => "2.0",
      "id" => @id,
      "method" => method,
      "params" => params
    }

    uri = URI.parse(@url)
    http = Net::HTTP.new(uri.host, uri.port)
    req = Net::HTTP::Post.new(uri.path)
    req.content_type = "application/json"
    req["Authorization"] = "Bearer #{ENV.fetch('MCP_SERVER_TOKEN')}"
    req.body = request.to_json

    JSON.parse(http.request(req).body)
  end
end

client = MCPClient.new
puts client.call_method("tools/list")
```

## エラー処理

サーバーは標準の JSON-RPC 2.0 エラーコードを使用します。
- `-32700`: パースエラー
- `-32600`: 不正なリクエスト
- `-32601`: メソッドが見つからない
- `-32602`: 不正なパラメータ
- `-32603`: 内部エラー

ツールが扱える失敗（ファイル不在、予算拒否、プロバイダーエラーなど）では、`success: false` と `error` メッセージを含む結果を返します。引数が正しくないときは `-32602`（"Invalid params"）、ツールの中で予期しないエラーが起きたときは `-32603`（"Tool execution failed"）を返します。

```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "error": {
    "code": -32602,
    "message": "Unknown tool: example_tool"
  }
}
```

## セキュリティ

- パッケージ版アプリでは、サーバーのポートは `127.0.0.1` にだけ公開されるので、ローカルネットワークからは届きません。
- すべてのリクエストは `MCP_SERVER_TOKEN` のトークンを示す必要があります。それ以外のリクエストには 401 を返します。
- すべてのプロバイダー呼び出しはユーザー自身の API キーを使用し、生成されたファイルは `~/monadic/data` 配下に手元で保持されます。
- トークン予算は暴走した消費を止めるハード上限です。
- リクエストは `application/json` でなければならず、Web ページからのものは受け付けません。`Origin` ヘッダーを含むリクエストや、`localhost`・`127.0.0.1`・`[::1]` 以外のホスト名を指すリクエストは拒否されます。MCP クライアントはどちらも送りません。

## 既知の制限事項

- MCP の `resources` および `prompts` メソッドは未実装です。
- 書庫系ツールは Qdrant と embeddings コンテナを必要とします。
- `monadic_analyze_video` はフレーム抽出のため Python コンテナを必要とします。
- 生成・解析系ツールは、該当プロバイダーの API キーを必要とします。
- `monadic_analyze_image`、`monadic_transcribe_audio`、`monadic_analyze_video`、`monadic_generate_code` には `provider` の指定が必要です。リクエスト（ファイルがあればそれも）は指定したプロバイダーにだけ送られ、キーのある別のプロバイダーが自動で選ばれることはありません。
- `monadic_transcribe_audio` は、ファイル全体を一度に文字起こしします（25 MB まで）。`timestamps: true` を指定すると（OpenAI、Google Gemini、xAI Grok）、各行の先頭に録音の中での時刻が付き、50 分までの録音を 25 MB の上限なしで受け付けます（AAC と Opus も）。文字起こし（`transcript.json`）と字幕（`.vtt`、`.srt`）は共有ボリュームの `transcriptions/` の下に保存され、結果にはそこでのパスが示されます。この方法はバックグラウンドで実行する必要があり（`monadic_submit`）、返すテキストは 32 KB までです（切った場合は `truncated` で示します。保存した文字起こしは全文です）。最新の Python コンテナが必要です。
