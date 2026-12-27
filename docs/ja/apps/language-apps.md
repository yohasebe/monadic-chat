# 語学学習アプリ

語学の練習・翻訳・通訳のためのアプリです。会話の練習のために、音声合成と音声入力を使えます。

## Language Practice

![Language Practice app icon](../assets/icons/language-practice.png ':size=40')

声を直接聞く先生と話して、言語を練習するアプリです。使い方は [Live Conversation](./chat-apps.md#live-conversation) と同じです。`Start` を押して話し、`End` を押して終わります。先生は、学んでいる言語と、会話をしたいか、先生のあとに続けて言う練習をしたいかを尋ねます。

- **訂正**：先生は、一度に 1 つだけ声で訂正し、言い直す機会をくれます。
- **説明**：**会話言語** で説明します。Automatic のときは画面の言語です。その言語でいつでも質問でき、練習する言語は変わりません。
- **発音**：先生は、どう聞こえたかと、次に試すことを伝えます。聞き分けられなかったときは、そう伝えます。点数は付けません。話した内容の文字は自動で作られるため、実際に言ったことと違う場合があります。
- **文字での質問**：[作業画面](../basic-usage/web-interface.md#work-screen)のホワイトボードに語や文を書き、声で尋ねます。GPT-Live では `ツール` のスイッチがオンのときに使えます。
- **まとめ**：頼むと、次に使う文をファイルに保存します。`ツール` のスイッチがオンのときに使えます。
- **間**：Live Conversation よりも長く待ってから、話し終わったと判断します。GPT-Live では、モデルが自分で判断します。
- **Meta の声**：声はそれぞれ 1 つの言語向けに作られていて、最初の声は英語用です。ほかの言語を練習したり、説明を聞いたりするときは、別の声を選ぶ必要がある場合があります。

Language Practice は、OpenAI、Google Gemini、Meta、xAI Grok で使えます。操作、費用、プロバイダーに送られるものは、[Live Conversation](./chat-apps.md#live-conversation) を参照してください。文字で練習するときや、ほかのプロバイダーを使うときは、[Chat](./chat-apps.md#chat) に頼みます。例：「やさしいフランス語で話して、私のメッセージごとに間違いを 1 つ直して」



## Translate

![Translate app icon](../assets/icons/translate.png ':size=40')

テキストを別の言語に翻訳するアプリです。アシスタントは、まず翻訳元と翻訳先の言語を尋ねます。語句の訳し方を指定したいときは、語句のすぐ後に、括弧に入れて訳語を書きます（`原文の語句(希望する訳語)`）。この組はセッションの語彙として保持され、その後の翻訳で使われます。数文を超える長い訳は会話の横の[作業画面](../basic-usage/web-interface.md#work-screen)に表示され、いちばん新しい版が表示されます（前の版は **版** で一覧できます）。短い訳は会話の中で答えます。言語と語彙は、作業画面にも 1 つのページとして表示されます。会話のフォルダの `notes/translation-notes.md` です。ターンがそれを変えたときや、ターンを削除したときに作り直されます。語彙の項目を足したターンを削除すると、その項目だけが元に戻ります。

Translate の対応プロバイダーは[モデル対応状況の表](../basic-usage/basic-apps.md#app-availability)を参照してください。それぞれの言語をどれだけうまく訳せるかは、プロバイダーによって違います。


## Voice Interpreter

![Voice Interpreter app icon](../assets/icons/voice-chat.png ':size=40')

話した内容を別の言語に翻訳し、その訳を音声で聞けるアプリです。アシスタントは、まず翻訳先の言語を尋ね、その後は話した内容を翻訳して、訳だけを読み上げます。話した内容は、質問や依頼であってもすべて翻訳され、アシスタントがそれに答えたり、実行したりすることはありません。例外は、翻訳先の言語を変えるよう頼んだときだけです。言語と、フレーズごとの原文と訳は、[作業画面](../basic-usage/web-interface.md#work-screen)に **Interpreter notes** のページとしてまとめられます。

Voice Interpreter の対応プロバイダーは[モデル対応状況の表](../basic-usage/basic-apps.md#app-availability)を参照してください。音声の設定は [音声パネル](../basic-usage/web-interface.md#speech-settings-panel)を参照してください。
