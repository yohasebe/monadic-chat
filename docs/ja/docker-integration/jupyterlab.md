# JupyterLab との連携

Monadic Chat は、Python によるデータの分析と可視化の環境である JupyterLab を、Python コンテナで起動できます。

## JupyterLab のインストール

JupyterLab は Python コンテナのインストールオプションで、既定ではオフです。

1. Monadic Chat を停止し、**アクション → インストールオプション** を開きます
2. **JupyterLab** をオンにして保存します
3. **アクション → Pythonコンテナをビルド** を選びます

入れていないときは、**JupyterLab を開く** と **JupyterLab で開く** は押せません。AI がノートブックを作り、実行し、表示するのに JupyterLab は要りません。

## JupyterLab の起動

Monadic Chat のコンソールで **アクション → JupyterLab を開く** を選びます。JupyterLab が動いていなければ起動し、ブラウザーで開きます。このメニューは、JupyterLab を入れた Monadic Chat が動いている間に使えます。

ページからノートブックを開いたときにも、JupyterLab が起動します。会話の中のノートブックのリンクか、[作業画面](../basic-usage/web-interface.md#work-screen)に表示したノートブックの下の **JupyterLab で開く** を押してください。ページは JupyterLab を起動していることを表示し、準備ができるとノートブックを開きます。履歴から会話を開いたときや、AI がノートブックを作って実行したときには、JupyterLab は起動しません。

- JupyterLab は `http://127.0.0.1:8889` で開きます。お使いのコンピューターからだけ接続できます
- JupyterLab は、起動のたびに新しく作られるトークンを求めます。Monadic Chat はトークンを付けて開きます。トークンのないアドレスでは、ログインのページが表示されます

![アクション メニュー](../assets/images/figures/menu-actions.svg)

JupyterLab は共有フォルダ（`/monadic/data`）で起動するので、`~/monadic/data` に置いたファイルをそこで使えます。

## JupyterLab の停止

**アクション → JupyterLabを停止** を選びます。ブラウザーのタブを閉じても JupyterLab は動き続け、Monadic Chat を止めると止まります。

## Jupyter Notebook アプリを使う

Jupyter Notebook アプリでは、チャットの AI エージェントにノートブックを頼みます。エージェントは次のことができます。

- 会話のフォルダ（共有フォルダの `conversations/…/work/`）にノートブックを作り、実行する
- セルの結果を読み、エラーになったセルを直して、もう一度実行する
- セルの追加、変更、移動、削除

ノートブックは、セルの出力（グラフを含む）と一緒に[作業画面](../basic-usage/web-interface.md#work-screen)に表示されます。セルは、そこに出ている番号で指せます。[Chat](../apps/chat-apps.md#chat) でも、会話でコードの実行を許可すると、同じようにノートブックを作れます。

エージェントが変更し実行するのは、今の会話で作ったノートブックです。履歴から続ける会話でも、その会話のノートブックはそのまま使えます。作業画面に置いた自分のノートブックは、AI が読むだけで、変更も実行もしません。

実行するたびに新しいカーネルが立ち上がり、セルを上から実行して、最初にエラーになったセルで止まります。実行を止めるには **キャンセル** を押します。

Jupyter Notebook アプリは、OpenAI、Anthropic、Gemini、Meta、xAI で使えます。

## JupyterLab を使うときのヒント

- **保存したファイル**：`/monadic/data` に保存したファイルは、お使いのコンピューターの `~/monadic/data` に残ります
- **Python のパッケージ**：ノートブックのセルで `!uv pip install --no-cache package_name` と実行すると、パッケージが入ります。入れたパッケージは、再ビルドや更新などでコンテナが作り直されるまで残ります。再ビルドの後も残すには[Python コンテナ](python-container.md)を参照してください
- **ターミナル**：JupyterLab の Terminal で、Python コンテナのシェルが開きます

## グラフの日本語

matplotlib のグラフの日本語は、Python コンテナに入っている Noto Sans CJK JP で表示されます。

たとえば、次のコードのラベルは日本語で表示されます。

```python
import matplotlib.pyplot as plt

plt.plot([1, 2, 3], [1, 4, 2])
plt.title('日本語のタイトル')
plt.xlabel('横軸')
plt.ylabel('縦軸')
plt.show()
```

## 関連するアプリ

- **Code Interpreter**：JupyterLab を開かずに、チャットで Python のコードを直接実行します
- **Jupyter Notebook**：チャットで Jupyter のノートブックを作成・編集します
- どちらのアプリも、JupyterLab と同じ Python の環境を使います
