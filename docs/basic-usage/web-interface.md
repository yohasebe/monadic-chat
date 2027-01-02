# Monadic Chat Web Interface

![The web interface](../assets/images/figures/web-interface.svg)

1. The name of the app. Click it to reset the chat (the current app is kept).
2. The menus **Session Controls**, **Conversation Language** and **Theme**. See [Header Menus](#header-menus).
3. The layout: the conversation and the sidebar side by side, the conversation only, or the sidebar only.
4. **Current settings** and **Session**, with the app and model of the session. See [System Settings Screen](#system-settings-screen).
5. The conversation, one card for each message. See [Message Cards](#message-cards).
6. The message box and its buttons. See [Message Input](message-input.md).
7. The sidebar's tabs: **Information**, **Work screen**, **Files**, **History** and **Library**.
8. The panels of the chosen tab. See [Sidebar Panels](#info-panel).
9. The status bar: what Monadic Chat is doing now. See [Status Bar](#status-bar).

The web interface is made up of the conversation area, the message input area, a set of side panels, and the status bar.

## Browser Modes :id=browser-modes

Monadic Chat supports two different browser modes for accessing its web interface:

### Internal Browser Mode :id=internal-browser-mode

The internal browser mode runs within the Electron desktop application, providing a dedicated window with Monadic Chat-specific features.

In internal browser mode, four buttons are at the right of the status bar (hover over each for its name):
- **Zoom out**: Decrease the page zoom factor
- **Actual size**: Reset page zoom to default
- **Zoom in**: Increase the page zoom factor
- **Console**: Show the main console window

On a narrow window, **Zoom out** and **Zoom in** are not shown. **Session Controls** has **Reset All** in this mode (see [Header Menus](#header-menus)).

### External Browser Mode :id=external-browser-mode

In external browser mode, Monadic Chat opens your default web browser on the local server.

The server answers only the app and browsers the app opened. Open the browser from the app: **Browser** in the main window, or **Open in External Browser** in the menu. A browser opened this way can open `http://localhost:4567` again, in another tab or from a bookmark, until Monadic Chat is started again. A browser the app did not open shows a message asking you to open it from the app.

An HTML page of the shared folder opens in the external browser, not in the Monadic Chat window. It shows the files beside it at the top of the shared folder, such as images and videos. The address the browser then shows is answered to any browser on this computer and reads those files for up to 12 hours: do not pass it on, and bookmark `http://localhost:4567/data/<file name>` instead.

## Language Settings :id=language-settings

Select the **Conversation Language** in the header: click it and choose from the list, or type part of the language's name to find it. It sets the language for speech-to-text, text-to-speech and the AI's responses. 57 languages are available, plus **Automatic**: the AI answers in the language you write in, and where it speaks first, it begins in the language of the interface. Right-to-Left (RTL) text display is applied for Arabic, Hebrew, Persian, and Urdu.

You can change the language at any time during a conversation. The choice is kept in the browser. The language of the interface itself is set with **UI Language** in the settings window (see [Console Panel](./console-panel.md#settings-panel)).

## System Settings Screen :id=system-settings-screen

![System settings](../assets/images/figures/system-settings.svg)

1. **Base App**: the app of the session.
2. **Model**: the model to use. **All** lists every model of the provider.
3. **Reasoning Effort** and **Show Thinking**: how deeply the model reasons, and whether its thinking is shown.
4. **Initial Prompt for AI Assistant**: the system prompt, which you can read and edit. In Chat, Live Conversation and Language Practice it is **App system prompt**, read-only, with **Additional system prompt** for your own instructions.
5. **Limits**: **Max Context Size** and **Max Output Tokens** — how many messages stay in the context, and how long a reply can be. Each has a switch.
6. **Start Session**: starts the conversation with these settings.

This screen is where you choose the app and model for a session and adjust the conversation parameters. Once a session starts, the bar at the top has two tabs, **Current settings** and **Session**: **Current settings** shows this screen and **Session** shows the conversation, where you left it. **Continue Session** under the settings also goes back to the conversation. After you open a chat from the history, **Session** continues it, as **Continue Session** does. The bar also shows the app, the model and badges.

**Base App** <br />
Select one of the basic apps. Each app has different default parameters and initial prompts. See [Base Apps](./basic-apps.md) for details.

**Behavior** <br />
How the AI works with you on a document on the work screen from the next message on. In Chat, choose one:

- **None**: no document is kept from turn to turn.
- **Iteration**: a draft goes on the work screen and is revised there. It cannot be chosen with Grok.
- **Accumulation**: a text grows on the work screen, a part added at a time.
- **Facilitation**: the AI leads you step by step toward a goal and keeps your progress on the work screen.

Every other app always works in its own way, shown as **Behavior (fixed)**: Mail Composer, Translate and Coding Assistant by iteration (with Grok, by none), Novel Writer by accumulation, Math Tutor by facilitation, and the rest by none.

**Model** <br />
Select the AI model to use. Available models depend on the selected app; turn on **All** to list every model of the provider. Deprecated models are not listed.

**Reasoning/Thinking Control** <br />
Adjust the reasoning depth for models that support advanced thinking. Models with mandatory adaptive reasoning continue to reason even when reasoning controls are off or the app uses structured output; these settings do not eliminate reasoning costs. On such models, an app that asks for no reasoning runs at the lowest level the model offers. Hiding the thinking trace only changes its display. The selector adapts to each provider's terminology (OpenAI: Reasoning Effort, Anthropic: Thinking Level, Google: Thinking Mode, xAI: Reasoning Effort, DeepSeek: Reasoning Mode).

**Show Thinking** <br />
Show or hide the model's thinking/reasoning trace as a collapsible "Thinking Process" panel in each response. The toggle appears only for models that support thinking (with Meta's models it cannot be turned on: Meta does not return their thinking), and it is linked with the reasoning control: turning it on while the reasoning effort is "None" raises the effort to the model's lowest thinking level, and setting the effort back to "None" turns the toggle off until you choose another effort. The toggle starts on, except with Ollama, where it also decides whether the model thinks. Apps that answer by voice (Voice Chat and Voice Interpreter) start with the thinking hidden, also for models that have no toggle. In [Live Conversation](../apps/chat-apps.md#live-conversation) and Language Practice this toggle is not shown, because realtime models do not emit a reasoning trace.

**Initial Prompt for AI Assistant**<br />
Display or edit the system prompt sent to the AI.

**Additional system prompt**<br />
In Chat, Live Conversation and Language Practice, press this button in the **Current Settings** tab to open a field for instructions of your own for the chat, up to 8,000 characters: for example the length, style or language of the replies. The button has a check mark while the field has text. They are sent after the app's system prompt, which is shown read-only under **App system prompt**. In Chat, a change made during a chat is used from the next message. A live conversation takes the instructions when you start it and has them until you end it; a change is used from the next time you start one. The chat keeps the instructions its messages were sent with: they come back with a chat from the history and with an exported file. In a chat that hides words, the words are hidden in them too, and the **Anonymize** panel shows them when they changed.

**Initial Prompt for AI User**<br />
Display or edit the system prompt for the AI User feature.

**Limits**<br />
Opens the two limits below.

**Max Context Size** <br />
The maximum number of messages to keep active in the conversation context. The field shows the value in use: 100 unless the app sets its own; the switch is on for apps that set one.

**Max Output Tokens** <br />
Limit the maximum number of tokens in the API response. The field shows the value in use: the selected model's maximum output, or 4000 for a model with none listed. For a reasoning model the limit is set to its maximum and cannot be changed.

**Workflow Viewer**<br />
Show a live diagram of the selected app (Hidden, In Panel or Floating) — how input flows to the response, and which tools, agents and features the app can use. See [Workflow Viewer](./workflow-viewer.md).

**Start Session / Continue Session** <br />
Start a new chat or continue your current conversation.

**Session Indicator Badges**<br />
The bar at the top shows the current reasoning effort (when it is not off). In [Live Conversation](../apps/chat-apps.md#live-conversation), some of these settings have no UI, so the corresponding badges do not appear.

## Header Menus :id=header-menus

Three menus are at the right of the header. On a narrow window, only their icons are shown.

**Session Controls**<br />
- **Import**: Load conversation data from a JSON file. If the saved session uses a deprecated model that has a successor, the successor is used and a notification is shown
- **Export**: Save the current conversation to a JSON file
- **PDF Export**: Save the current conversation as a PDF file with syntax highlighting and formatting
- **Reset Conversation**: Clear the current conversation and reset parameters to defaults while keeping your app selection
- **Reset All**: After you confirm, reload the page and return to the initial app selection. Saved settings, such as the theme, the conversation language and the layout, and the history are kept. Shown in the internal browser

**Conversation Language**<br />
See [Language Settings](#language-settings).

**Theme**<br />
System, Light or Dark.

## Status Bar :id=status-bar

The bar at the foot of the page shows what Monadic Chat is doing now:

![Kinds of status](../assets/images/figures/status-kinds.svg)

1. Ready, or a step is done.
2. Work under way. The time it has taken is at the right, with **Cancel** to stop it.
3. A notice or an error, with an amber or red icon. It stays until you close it with ×.
4. The page is not connected to Monadic Chat. In the internal browser, the page connects by itself once Monadic Chat runs, and what you typed stays in the message box. In an external browser, after Monadic Chat was stopped, copy what you typed and open the page from the app again.

A notice or an error that comes while the AI is working waits behind a button that counts the notices; click it to read them. When the bar cannot show the whole text, click **Full text**.

## Message Cards :id=message-cards

Each message of the conversation is a card. The header of an assistant's card has these buttons:

![Buttons of an assistant's card](../assets/images/figures/message-buttons.svg)

1. **Copy**: copies the message's text.
2. **Start TTS**: reads the message aloud.
3. **Stop TTS**: stops the reading.
4. **Delete**: removes the text of the message or of the turn (your message and the reply), or deletes the turn and all following turns. Removing a text leaves the card, marked `Text removed`, in its place: its images, thinking, second opinion and terminal runs go with it, and it cannot be undone. The AI is told only that a text was removed. What other messages, state notes, the additional system prompt and files say stays (for [Common Ground](#common-ground), see there), and so do the files the turn made. The last turn is deleted with its cards. When the range holds several of your messages, they are listed, a line each: point at one for the whole text, or copy it with its button. When the range runs from the start of a turn to the end of the chat, the words of its first message can go back into the input box, after what is written there. When a message you delete drew on a whiteboard, you can choose whether the shapes the AI added go with it. If the AI used the [package installer](../docker-integration/python-container.md#chat-packages) in a turn and later turns exist, you can only delete that turn together with all later turns, and you cannot edit its reply; its texts can still be removed. This also applies when you stop the reply before it appears. Deleting messages leaves installed packages in place. After an installation attempt, a warning appears when your last message returns to the input box for editing or after an error.
5. **Edit**: lets you change the message's text. The card is marked `Edited` (`Edited by you` on a reply), and later messages stay as they are. The earlier text is not kept, and a reply's thinking, second opinion and terminal runs go with it; state notes made from it stay. Your last message without a reply goes back into the input box instead.
6. The turn number. A message whose reply you stopped counts as a turn. Numbers are updated after deletion.
7. Green while the message is within the context sent to the model.

A user's card has **Copy**, **Delete** and **Edit**.

- **Web search** is set in Settings (**General › Sources the AI can use**): the AI searches when you ask for it or current information is needed, in apps that search. A change takes effect after Monadic Chat restarts. In [Live Conversation](../apps/chat-apps.md#live-conversation), web search is also part of the app's own **Tools** switch (off by default).
- **Formulas**: formulas in answers are drawn with KaTeX in every app. A formula is written as `\( … \)` in a line, or `\[ … \]` or `$$ … $$` on a line of its own; `$ … $` is also read as a formula, but an amount such as $5 is shown as it is.

## Sidebar Panels :id=info-panel

![Tabs of the side column](../assets/images/figures/side-column.svg)

The sidebar has five tabs at the top: **Information**, which holds the panels below, **Work screen** (see [Work Screen](#work-screen) below), **Files** (see [Files Tab](#shared-folder-panel)), **History** (see [History Tab](#chat-history-panel), shown while chats are kept) and **Library** (see [Library Tab](#library-tab)). The page opens on Information. Click a panel's title to collapse or expand it.

The tabs, and the bar with **Current settings** above the conversation, stay at the top while the column under them scrolls. Drag the border between the conversation and the sidebar to change the sidebar's width; you can also select the border with the Tab key and use ← and → (Home and End for the narrowest and widest). The width is kept, and is the same for every tab.

The three buttons at the right of the top bar choose the layout: **Side by side** shows the conversation and the sidebar, **Left only** the conversation alone, and **Right only** the sidebar alone, at the full width. Back to side by side, the sidebar has the width you set. The layout is kept. When only the conversation is shown and you open something in the sidebar (for example an item of the work screen from a line in the conversation), the layout returns to side by side. On a narrow window, the sidebar and the conversation take turns at the full width: **Left only** and **Right only** show one of them, and **Side by side** shows the conversation first; press it again to switch to the sidebar.

**Monadic Chat Info**<br />
Links to the homepage and GitHub, the current version, the name and description of the current base app, and the list of **Available Variables**.

**AI Assistant & AI User**<br />
The models in use for the assistant and for the AI User feature, and the statistics of the current session (message and token counts).

### Common Ground :id=common-ground

In Chat, what you ask for from now on is kept for the chat and used in later replies. Say it in the chat: "From now on, answer in Japanese", or "The purpose of this chat is to plan my talk". The AI picks out the passage, and the reply shows it in your own words with **Undo**. A request for one time ("shorter, please") is only followed; repeating it does not make it a rule.

- One purpose and up to five standing wishes are kept. What you ask for at the time comes first.
- A new wish about the same thing takes the place of the earlier one, and "stop doing that" removes it.
- The reply asks with **Keep** and **Do not keep this** when the words are in a quotation or in code, when your message is over 1,000 characters or came with files or a selection, when the AI read a page, a file or a tool's result for the reply, and when the AI puts the wish in its own words. A question you leave without an answer ends with your next message.
- The **Common Ground** panel of the **Information** tab lists what is kept, with the turn it is from, and your additional system prompt. It is for viewing; to change something, tell the AI in the chat.
- It holds for this chat only. It comes back with the chat from the history. In a chat read from a file, each item waits until you press **Use**.
- When you edit the message an item is from, the item is not used until you press **Use**. When only a part of the message was kept, say again what you want to keep. Removing the text of the message removes the item.
- Deleting the end of the chat brings back what held before it. The confirmation lists what will be used again.
- An item is not a permission: running code, searching past chats and pressing buttons are asked for as before.
- An item you take away is no longer followed, but your earlier message stays in the chat, and the AI may still read it. A message written by the AI User and sent counts as yours.
- In a chat that hides words, they are hidden in the items too. An item in which such a word begins or ends partway is not given to the AI, and the panel says so.

## Work Screen :id=work-screen

The **Work screen** has four tabs, one in front at a time: **Files** (what you and the AI put out, the newest on top), **Whiteboard** (the chat's whiteboard), **Browser** (the browser the AI uses in the current conversation, shown as it draws while its tab is in front) and **Terminal** (the code and commands of the AI's newest reply that ran any, and what they printed; in an app that does not run code, it says so). Choose a tab by clicking it, or with ← and →, Home and End while a tab has the focus.

![The work screen](../assets/images/figures/work-screen.svg)

1. The desk: what was placed in this turn and the last, one item under another. Point to an item's name to see where it is in the shared folder.
2. Who placed the item.
3. The item's menu and its ×. The menu has **Into Now**, saving, and **Show the source** or **Show it drawn** for a file that is drawn. The × closes the browser and the open whiteboard wherever they are, takes off what you placed in this turn (a file you put from your computer then, not yet sent, is moved to the `trash` folder of the chat's folder too), and takes anything else off the desk (the turns that had it can bring it back).
4. The item chosen, marked by a band at its left.

The work screen is shared by you and the AI, like a desk between you. When you put a file on it, take an item off it, or draw on a whiteboard, the AI is told with your next message what changed: who did it and to which item (for a whiteboard, how many shapes were added, changed or removed), not what the item shows. When its answer depends on what an item shows, the AI looks at it (see [What the AI Sees of the Work Screen](#work-screen-ai)). The AI can also bring an item of the work screen back before you, such as an earlier image or a whiteboard, when it talks about it; as with a new item, the work screen only announces it while you are typing. An item you put, make or open yourself is always shown, as when you click its tab.

### Now and Latest :id=work-screen-desk

The **Files** tab shows the desk as it is now, as the AI sees it: what was placed in this turn (Now) and what the last turn that placed files put there (Latest), in one list. A tag beside each item's name says who placed it (`You` or `AI`, with `This turn` for what this turn placed); what earlier turns placed is shown a little lighter. The number of items in Now is shown when it nears its limit of 10. Each item is shown open; the chevron before its name folds it to its name, and opens it again.

The items are shown one under another, newest first: Now, then Latest. The item chosen is marked by a band at its left and has its buttons below it; each other item has its name above it; click another item, or move to it with the keyboard, to choose it (that click only chooses it). The ← and → keys choose the item before or after. Marking a part of an item and selecting its text work on the item chosen; each item keeps its own marks. One whiteboard is shown at a time, the one chosen.

When a turn that placed files ends, its files become Latest, and what was Latest leaves the desk (it is put away): when the AI makes a new file from one you placed, yours is put away. A file that arrives for an earlier turn after a later one placed files is put away too. A turn of text only, or one that only drew on the whiteboard or used the browser, leaves the files where they are. What was put away is shown on the work screens of the turns that had it. When those messages are deleted, ask the AI to bring a file back by its name.

**Now** holds up to ten items, the open browser and whiteboard included. When it is full, nothing more is put there: take an item off with its ×, or wait for the turn to end, when its files move to Latest. A browser opened while Now was full is shown once you take an item off.

### Viewing Earlier Turns and Bringing Items Back :id=work-screen-earlier-turns

To see the desk as an earlier turn left it, click the layers button on that message's card: the work screen shows that turn's items as they were, only to look at (an image with the marks it had then, a drawing or a text drawn, a PDF a page at a time, a video to play; a browser open then is shown by the picture of its page that turn left, or by its address when none was kept: see [The Browser on the Work Screen](#work-screen-browser)), and **Back to now**, or sending a message, returns to the present desk.

That desk is shown by the same tabs (the **Terminal** tab shows the runs of the latest reply that had run any by then), first the tab you had in front when you sent that message. A reply's desk is shown first in the tab the AI's work brought forward last, or, when it brought none forward, in the tab you had in front when you sent the message it answers. When no tab is known, the **Browser** tab comes first if pictures of the browser were sent with the message, and otherwise the first tab that held something. Choosing a tab shows what that tab held then. The **Browser** tab of both your message's desk and the reply's desk shows the pictures of the browser your message was sent with; a picture that can no longer be read is listed as such.

**Bringing an item back**: To talk about an item again, use the button beside its name: **Return to the present work screen** puts it in Now as it is now (its file may have changed since), **Return the whiteboard to this state** makes the open whiteboard the state that turn left (the whiteboard as it was is kept first; with none open, one is opened), and **Open this page again** opens the page in the browser at the address it had, through the same checks as an address you type (a login, what was typed and where the page was scrolled do not come back). An item on the desk already has no button. The newest 50 states and 50 pages can be brought back; the files of older ones move to the `trash` folder of the chat's folder once no turn's work screen shows them.

### Files on the Work Screen :id=work-screen-files

**From the shared folder**: The work screen shows files of the shared folder: images, text files (with line numbers; a long file shows its beginning), audio, video, and PDFs (a page at a time: move between pages with ‹ and › or the ← and → keys, zoom with − and +, and select text on the page; a page is shown whole, and a page zoomed wider than the work screen is moved by dragging it with the hand button on, or with the arrow keys while the button has the focus; press the button again to select text), and Jupyter notebooks (`.ipynb`, read only: each cell with its number and what its last run showed; nothing in it runs, and an interactive output such as a Plotly chart is shown only when the notebook saved an image of it).

To open one, click it in the [Files tab](#shared-folder-panel). The AI can also show a file of the shared folder there while it talks about it. A file is not copied: if it changes or is removed in the shared folder after it was opened, the work screen says so; **Open it as it is now** shows the file again as it is. **Reload** reads a file shown again at any time. **Save** saves a copy of the file under its own name, as long as it is still the version shown. A file opened again, by you or by the AI, takes the place of the one shown before.

**From your computer**: The button beside the tabs (shown while **Files** is in front) puts files of your computer on the work screen: choose them, or drop them on the work screen (up to five at a time). A file dropped while another tab is in front brings **Files** to the front; when you move to another tab before the file is on the work screen, the **Files** tab is marked instead. Each file is saved in the chat's folder of the shared folder (`inputs/`) and shown as an item of the work screen, so you and the AI can look at it and point at it, as at a file opened from the Files tab.

The kinds are those the work screen shows, and some it only holds: Word, Excel and PowerPoint documents (`.docx`, `.xlsx`, `.pptx`), MIDI files, and audio and video it does not play (`.mkv`, `.avi`, `.opus`, `.aac`). Audio, video and MIDI files may be up to 2 GB each, the documents up to 200 MB, and the other kinds up to 64 MB. A file over 64 MB cannot be saved from the work screen; it is in the chat's folder. A file it only holds is shown as its name, type and size; the AI is told what it is, and can read the text of a Word, Excel or PowerPoint document. A file of another kind, or whose contents do not match its name, is not put, and the work screen says why.

**Made by the AI**: The **Files** tab shows the images the AI makes, such as an image generated by [Image Generator](../apps/image-generator.md). Each image is a file in the chat's folder of the shared folder: point to its name to see its path, and its menu saves a copy anywhere you choose. Its × takes it off or puts it away as for any other item; the file stays in the shared folder. The conversation shows one line with the image's path and **Save as…**; click the path to show the image in the work screen.

The AI can also write a text it made, such as a table, a diagram, a chart or a long document, as a new file in the chat's folder and show it in the work screen in one step. A line under the reply names each file the AI showed in the work screen; click it to show that version again (if the file changed since, the work screen says so). A line for a section of a long text the AI writes over turns (such as a story in [Novel Writer](../apps/writing-apps.md#novel-writer)) opens the whole text as it is now, at that section. Such a text shows each section as the AI wrote it last; deleting the turn that rewrote a section shows the version before it again. **Versions** under the text lists every version its sections have in the chat, newest first; click one to open it as a file of its own.

**State notes**: The work screen shows the state notes of an app that keeps [Session State](../advanced-topics/monadic-mode.md#state-notes): a page of what the app has recorded in the chat, such as Chat's topics, people and notes. The page is made again when a reply changes the state or a turn is deleted. When the page is the first item of the chat's work screen, the sidebar switches to it, as for other new items; after that, it is updated in place and the sidebar stays where it is.

**Text files that are drawn**: Some text files are drawn: Markdown (`.md`), Mermaid diagrams (`.mmd`), tables (`.csv`, `.tsv`: the first row is the header, and the first 2,000 rows and 50 columns are shown), SVG images, static HTML pages (`.html`: scripts do not run, links do not open, and only images embedded as `data:` show), Vega-Lite charts (`.vl.json`, with the data in the file), draw.io diagrams (`.drawio`, the first page; images the diagram names are not loaded), and tunes in ABC notation (`.abc`, drawn as a score). **Show the source** in the item's menu shows the text with line numbers, and **Show it drawn** draws it again. Code (by its extension, such as `.py` or `.rb`) and the code cells of notebooks are shown with syntax highlighting, and math in Markdown and in the text cells of notebooks (`$...$`, `$$...$$`, `\(...\)`, `\[...\]`) as formulas. Nothing drawn is loaded from the network. A file larger than 8 MB, or one that cannot be drawn, is not drawn: the work screen says why, and **Source code** shows its text.

**Size and zoom**: An image, a drawing (an SVG, a diagram, a chart) or a video is shown at most its own size and the window's height; drag its bottom right corner to show it smaller or larger.

The − and + buttons above an image zoom it; a zoomed image is moved with the hand button, as a PDF page is. Click an image in the conversation, one you sent or one a reply shows from the shared folder, to show it in the work screen. Click an image in the work screen (or press Enter on it) to show it larger; click it again, or press Esc, to close it.

### The Browser on the Work Screen :id=work-screen-browser

The **Browser** tab, the first time it is shown in a chat, shows the browser's item at once, waiting, and opens it again on the page it showed when it closed (its address and title are kept with the chat's work screen); a spinner shows in the tab while the browser's services start. When no page is kept, it shows an address bar, and the browser starts when you type an address and press Enter; after the browser closed, **Open the browser** in the tab opens it again.

The address bar above the browser shows the address of its page; type another and press Enter to open it (`https://` is added to an address typed without `http://` or `https://`).

**Operating it**: You can operate the browser while no reply runs. Click, double-click or drag to select, and scroll with the wheel once you have clicked in it. Typed text, text typed with an input method such as Japanese (when it is committed) and pasted text go to the page as text; Enter, Tab, Backspace, Delete, the arrow keys, Home, End, Page Up and Page Down go as keys, and Ctrl or ⌘ with A, Z or Y selects all, undoes or redoes. The first click or key on the browser starts operating it and chooses its item; the item is outlined while keys go to the browser. Esc, **Stop operating**, clicking outside the browser and a reply starting end it.

While you operate it, the pointer hovers over the page as in a browser and takes the shape the page gives it, and the toolbar says the browser is being operated; while you do not, **Click to operate** shows over the browser near the pointer. The arrow buttons above the browser go back and forward in its history, as a click does; a spinner shows there while a page loads. With the pointer over the browser, a thin scrollbar at the right edge of its picture shows where the page is scrolled; drag it or click its track to scroll the page, as a click does. Text typed with an input method is shown where you last clicked in the browser while you compose it, and goes to the page when committed. Pointing at **Click to operate** says that what the browser shows can be sent to the AI when the AI looks at it, and is kept as pictures of the turns.

**Dialogs, and what is not supported**: A dialog of the page is shown in the item with its text and the site that opened it: answer a message with **OK**, a question with **OK** or **Cancel** (with a box for the text when the page asks for one), and a question about leaving the page with **Leave** or **Stay**. A dialog left unanswered for 30 seconds, or open when the operation ends, is answered Cancel (a message, OK). The right-click menu, choosing a file, downloads and new windows are not supported; the item says so when a page tries one of them, and the browser stays on its page.

**The AI in the same browser**: The AI's browser tools act in this same browser, so a site logged in to there is used by the AI with that login. The AI's browser tools do not open local or private network addresses (such as `localhost`, `192.168.x.x` or `host.docker.internal`); you can open them from the address bar, and while such a page is shown, the AI neither acts on it nor reads it. In the address bar, `localhost` means the browser's own container, not your computer: use `host.docker.internal` to open a page your computer serves. Monadic Chat's own services cannot be opened in the browser. An open browser stays in Now from turn to turn, so the AI can go on with a page you opened, and you with one it opened.

**An application made in the chat**: A web application made with [Auto Forge](../apps/auto_forge.md) runs in this browser, in front of the page it shows; a new one normally opens when the reply that made it ends ([Using a Web Application](../apps/auto_forge.md#using-a-web-application)). Opening an address goes back to web pages; the hammer button beside the address bar shows the application again.

**When it closes**: The browser stays open after the reply and closes after five minutes without use. Up to two chats can have a browser open at a time; when every browser is in use, opening another is refused after a few seconds. **Reset Conversation** closes it, and so does its ×. While it is open, the browser keeps the cookies and logins of the sites opened in it; they are gone once it closes. While another tab is in front, the browser is not shown or watched. When it closes, it goes from the **Browser** tab; the pictures of the turns it was used in stay.

**Pictures of the turns**: When a turn in which the browser was used ends (you or the AI opened a page or acted on it there, or the AI looked at it), a picture of the page as that turn left it is kept in the chat's folder (`pages/`), named by the page's title, with its address (without the part after `?` or `#`). The picture is not kept again when the page, at the same address, looks the same as in the last picture. A turn that left the browser untouched keeps no picture. When no picture can be taken, the page is kept as its address only. The desk shows the browser itself, not these pictures: an earlier turn's work screen, shown from its message, shows the browser by the picture of that turn (by its address for a turn that kept none), and the AI can still look at the pictures of earlier turns, sent to it as they are. The pictures are in the [Files tab](#shared-folder-panel) of the sidebar; one opened from there is shown on the work screen and can be marked like any other image.

### The Whiteboard :id=work-screen-whiteboard

The **Whiteboard** tab opens the chat's whiteboard the first time it is shown in a chat: the first time, a new one in the chat's folder (`whiteboards/`); after it was closed, the same board as it was left, with **Open the whiteboard** in the tab. One whiteboard is open at a time: it stays in Now from turn to turn, and you and the AI go on drawing on it.

**Drawing**: Draw on it with the pen, a translucent marker, lines, arrows, rectangles, ellipses and text, in twenty colors and four widths. Choose the size of a text from seven, also while you type it. Pen strokes, rectangles and ellipses can be left unfilled, filled lightly or filled solid. The grid button shows a grid; while it is shown, the ends of lines, shapes and texts, and the edges of a shape you move or resize, are drawn to a grid line when they come near one (hold Alt to place them freely). The eraser takes away the shape you click, and you can undo, redo and clear the board.

**Changing shapes**: With the select tool, double-click a rectangle, an ellipse or a text to write its text (a rectangle's or an ellipse's text is shown in its middle). With the select tool, click a shape to choose it: drag it to move it, drag its handles to resize it (a text is only moved), pick a color, width, text size or fill to change it, press the arrow keys to nudge it and Delete to remove it.

To choose several shapes, Shift-click them, drag a box around them on an empty part of the board (the shapes wholly inside it are chosen), or press Ctrl+A or Cmd+A for all of them; Shift-click a chosen shape to take it out. Several chosen shapes are moved, restyled, nudged and deleted together, and only a single chosen shape has resize handles. The buttons for the chosen shapes duplicate them (Ctrl+D or Cmd+D), bring them to the front or send them to the back (`]` and `[`) and delete them; for a path, they also pick the color inside it. A line joining shapes moves with them when one of the shapes it joins is chosen with it; chosen without them, it is detached from them when moved.

**The AI on the whiteboard**: The AI can draw on a whiteboard in Now (the one your tab shows, or the one it placed in its reply), or, when none is open, on the chat's whiteboard opened again as it was left (a new one the first time); it is told who drew what is already there, and to ask you before starting from a blank board. It draws boxes and ellipses with text, arrows joining them, lines, texts and pen strokes. Arrows that join shapes follow them when you move them.

For a diagram of boxes and texts joined by lines, the AI can have them laid out in columns or rows in a free part of the board, set shapes already on the board in order the same way, and then move parts of it; a box grows to hold its text, and a new shape that would partly cover another is moved to a free place nearby. Arrows that join shapes go with right angles round the boxes in their way, and can carry a text such as "yes" or "no". The AI also draws pictures with paths: outlines with a line color and a color inside, which stay where it draws them; you choose, move, resize, recolor and remove a path as any other shape. Deleting the AI's message takes off the shapes it added, unless you choose to keep them.

When the AI looks at the whiteboard, it sees it as a picture, and is given the texts written on it and a list of its shapes.

**Saving and closing**: The whiteboard is saved a moment after you stop drawing, and when you send a message. A whiteboard can be drawn on while it is in Now. When you send a message or put a whiteboard away right after drawing, the message waits until the drawing is saved; if it cannot be saved, nothing is sent and the message stays in the box.

The board's × (**Close the whiteboard**) takes it off the desk and keeps its file to open again; the file and the board files of its states go with the chat's work screen. **Clear to blank** in its menu takes off every shape (Undo brings them back).

**The board of each turn**: When a turn in which it was drawn on ends, the board as that turn left it is kept beside it in the chat's folder (`whiteboards/whiteboard-1-t1.wb.json`) as a state, with an image of it (`whiteboards/whiteboard-1-t1.png`); a turn that left it as the last state has it, or in which the AI only looked at it, keeps none. The image is made by a tab of the chat. The desk shows the board itself, not these images: an earlier turn's work screen, shown from its message, shows the board as that turn left it when the board was drawn on or looked at in that turn, and lists the board without an image when it was blank or the turn left it untouched. The AI can still look at the board of an earlier turn. The images are in the **Files** tab.

### The Terminal :id=work-screen-terminal

The **Terminal** shows the code and commands of the latest reply that ran any, the oldest first, each with the folder it ran in and what it printed. It is for reading: ask the AI in the chat to run something. See [What the AI Can Use](ai-tools.md#tabs) for when it may, and [Pointing at Something](#work-screen-pointing) to point at lines of a run.

### Pointing at Something :id=work-screen-pointing

You can mark a part of a PDF page, an image or the browser's page, draw on an image, or select text, and your next message takes it to the AI. While a tab has marks not yet sent, the other tabs do not open until you send your message or remove the marks (the work screen says so), and the AI's work on another tab only marks that tab; an earlier turn's work screen can still be looked at.

**A part of a PDF page**: You can point at a part of a PDF page. Click the crosshair button above the PDF, then drag over the page: a translucent mark covers the part you mean (a click marks a small part around it). Click the crosshair again to draw another mark: a page takes up to eight, numbered when there are several. Click a mark to choose it; drag it to move it, or the sides and corners of the mark chosen to change its size. The button beside the crosshair chooses the shape (rectangle or ellipse) and the color (orange, magenta, cyan, green or yellow) of the next mark and of the mark chosen; × removes the mark chosen.

With a model that takes images, the next message you send takes a picture of each marked page: the part in view, widened to every mark on the page, with the marks drawn on it, and the AI is told which page it is and where each mark is. When a mark is outside the part in view, the picture includes the part of the page around it too, so the AI can receive more of the page than you see. The picture goes only with that message: to send another, move, change or add a mark. Marks sent are then shown lighter and stay where they are. A line on your message shows the picture sent; click it to show it in the work screen. The picture is kept with the chat, and once it was sent, also in the chat's folder (`sent/`); it is removed when you delete the message or the chat. Apps that generate images do not take a picture. When the AI looks at the PDF, it is also given the text inside the mark chosen.

**A part of an image**: You can mark an image on the work screen the same way: with a model that takes images, your next message takes the whole image with its marks drawn on it, and when the AI looks at the image, it sees it with the mark chosen.

**A part of the browser's page**: You can mark parts of the page the browser on the work screen shows. Click the crosshair button above the browser: the picture stops changing while you mark it, and **Back to live** returns to the page as it is now. Drag over the picture to mark a part with a translucent rectangle or ellipse; up to eight marks, numbered when there are several, are chosen, moved, resized, shaped, colored and removed as on a PDF. The crosshair is shown but cannot be used until the browser shows the page, while the page loads, while a reply runs, and while the browser shows a page on a local or private network (such a page is not sent to the AI). In an app whose work screen leaves the browser out, no picture is sent. With a model that takes images, your next message takes that picture with the marks drawn on it, and the AI is told the page's title, its address (without the part after `?` or `#`) and where each mark is. Sending the message, or a reply starting, returns the browser to live; the marks are not kept on the browser. A line on your message shows the picture sent, as for a PDF.

**Drawing on an image**: You can draw on an image in Now or Latest: press the pen button above it (or choose **Draw on it** in its menu), and draw over it with the whiteboard's tools. Drawing and pointing are not on at once. What you draw stays on the image while you choose other items, and your next message takes a picture of the image with your drawing (and your marks, if any) on it; you can send a drawing without marks. What earlier messages drew is shown lighter under what you draw now and cannot be changed; deleting a message takes off only what it drew, and **Erase marks** in the image's menu also erases its drawing with your next message.

When the AI looks at an image you drew on, it sees the image with what your messages drew on it (not what you are drawing now). When you ask an image model to edit such an image, it is given the image and the image with your drawing, so that it can follow what you drew; the image must be open in your tab, and the edit does not start otherwise. An earlier turn's work screen, shown from its message, shows the drawing that turn had. Whiteboards made on an image before keep their image under them.

**Text of a PDF page**: You can point at text of a PDF page by selecting it. When you select text on the page, a chip above the PDF says the selected text goes with your next message; × on it keeps the text from being sent. The text is kept when you click elsewhere, such as in the message box, until you send it or select other text. With the message, the AI gets the text, as one line, and the page it is on, quoted after what you wrote; up to 2,000 characters are sent, and the AI is told when the text was cut. Words you hide with anonymization are hidden in it as in your message. A line on your message shows the text sent; click it to see the text. This works with any model, and a mark and selected text can go with the same message.

**Lines of a text file**: In a text file, select lines to point at them. A chip above the lines says the lines go with your next message; × on it keeps them from being sent. With the message, the AI gets those lines as they are in the file, with their numbers: up to 400 lines and 8,000 characters, and the AI is told when they were cut. When the AI looks at the file, it is also given the lines you selected. A line on your message shows the lines sent; click it to see them.

**Lines in the Terminal**: In the **Terminal**, select lines of one run's code, command or output to point at them. The lines are marked, and the Terminal stops scrolling and stays in front until the mark goes: runs that come meanwhile are counted in the bar above it. A chip in the bar says the lines go with your next message; × on it takes the mark off. A selection is kept within the code, the command or the output it began in. The AI gets the lines as the Terminal shows them, up to the same limits as lines of a text file; sending the message takes the mark off. If that run is no longer in the Terminal, the message is not sent and you are asked to mark the lines again. In Live Conversation the mark stays until you take it off, and the AI is given the lines when it looks at the work screen. A line on your message says which lines were sent; the lines are not kept with the chat.

**When the AI points**: The AI can point you at a part of what your tab shows: lines of a text file, or text on a page of a PDF. The work screen marks it in violet, turns to that page or scrolls to those lines, and a chip above says where, with a few words from the AI; × on the chip takes the mark away, and so does sending your next message. A line under the AI's message says where it pointed; click it to see the place again.

### What the AI Sees of the Work Screen :id=work-screen-ai

**With each message**: When you send a message, the AI is told what is on the work screen: the name, path and status of each item (the whiteboard and the browser with their tab), the tab you had in front and the item you had chosen there, which items of that tab are in view (all or part of each, in order), and what part of the chosen item is in view (the lines of a text file, the cells of a Jupyter notebook, the page of a PDF, the position in audio or video, and how many characters you selected). The contents of the items are not sent this way. The tab in front when you send a message goes with it: the AI is told which tab you had in front and, in **Files**, the file you had chosen there (none when you had none).

**When the AI looks**: The AI can look at the item your tab shows, when it needs to see it: an image as it is, or a text file as text: either the lines you have in view and a few lines around them, or the file from its beginning (a long file is cut).

It looks at what the tab you had in front shows (the file you chose in **Files**, the whiteboard or the browser), as it is at that moment, or at another item of the work screen it names (one you put or drew on, for example, or the whiteboard or the browser while another tab is in front). An item that is not in front is looked at whole, and a whiteboard that is not in front as its shapes and texts, without its picture. With no file chosen in **Files**, the AI is given the list of the files on the desk instead and names the one to look at. In a live conversation, the tab in front is the one you had when you began to speak. If the file changed, the item was taken off, or you selected another item meanwhile, it looks at nothing rather than at something else. The AI puts away files only, and finds what was put away of a tab by name.

- **PDFs and documents**: A PDF is looked at as the part of the page in view (an image of it as your tab draws it), the text of that whole page, and any text you selected in it; or as the text of its first 100 pages. With Claude, Gemini and OpenAI models that read PDFs, the whole PDF is given as it is instead (up to 100 pages for Claude and OpenAI; up to 20 MB for Claude and OpenAI and 14 MB for Gemini). OpenAI models that read files are given a Word, Excel or PowerPoint document as it is in the same way. The AI sees its pages as they look, for that reply only. To see what is in view, the AI asks your tab, which answers while the work screen shows the file. The text of a PDF is read in the Python container; when it is not running, the AI gets the image and the selected text only.
- **The browser**: The browser is looked at as a picture of what it shows in its window (not the whole page), with the page's title and its address without the part after `?` or `#`; this works only in the desktop app's containers, not when the server runs on the host for development.
- **A file shown drawn**: When the work screen shows a file drawn, the AI cannot tell which of its lines are in view; it reads the file's text from its beginning instead, and is told that this is the text, not the drawing.
- **Notebooks**: A Jupyter notebook shown drawn is looked at by its cells, with the numbers the work screen shows: the cells in view, all of them, or the ones the AI names. It gets their code, their text and the text of their outputs (long ones are cut); an image in an output is only named.
- **Video and audio**: A video is looked at as the one frame its player shows, while your tab has it open; audio cannot be looked at. Where the chat offers [video and audio](ai-tools.md#video-audio), the AI analyzes them when you ask; otherwise it says so.

**Which models can look**: In a typed chat, the AI can look only with a model that takes images; in [Live Conversation](../apps/chat-apps.md#live-conversation) and [Language Practice](../apps/language-apps.md#language-practice), while **Tools** is on, it can look with any of their models, and the ones that take no images get the text only. A model that reads images but cannot use tools cannot look at the work screen itself: with each message you send, it is given the image or the part of the PDF page you have in view of the item you chose.

**What was looked at**: A line under the reply names each item the AI looked at and says how many times. Click the count to list what was sent to the AI provider each time (the lines, cells or pages, and when; point at one to see the version). A reply lists its first eight looks. What was not sent, or may not have arrived, has a line of its own. If the reply ends without an answer, the line is under your message. The conversation and the history keep that line, not what was looked at; an image that was sent is kept in the chat's folder (`sent/`), and is removed when no message of the chat names it any more. Click an entry of the list to show the image that was sent in the work screen; so do the buttons of the line under a reply that sent images for an image edit. If the chat is reset before the request is sent, nothing of it is sent.

### Switching Tabs, and Keys :id=work-screen-tabs

When the AI shows something new, the work screen shows it, unless you are typing a message. What you open yourself is always shown. If only the conversation is shown, the sidebar stays hidden. When something new comes or an item is updated while another tab is shown, the **Work screen** tab shows a dot until you open it.

When the AI works on a tab (draws on the whiteboard, uses the browser, shows or writes a file), that tab comes to the front once, and the sidebar turns to the work screen; when you moved to another tab, to another sidebar tab or to an earlier turn's work screen after sending, the tab is marked with a dot instead and the work screen announces it. When the AI opens a browser (see [The Browser](ai-tools.md#browser)), the sidebar switches to this tab, unless you are typing; then the work screen only announces it.

Move along the items of the tab in front with the ← and → keys while the work screen has the focus. While the work screen is longer than the sidebar, the ↑ and ↓ buttons at the right of its top row move to its top and its end. The chat has the same ↑ and ↓ buttons.

## Interaction Panel :id=interaction-panel

The panel is under the system settings, in **Current settings**.

- **Auto speech**: Automatically read the assistant's response aloud using synthesized speech
- **Easy submit**: Send messages with the Enter key, or by clicking **Stop** after speech input
- **Auto scroll while streaming**: Follow the response as it is written, with its headings, tables, code and formulas drawn; diagrams, scores and images come when they are complete. When the response is complete, it is shown from its first line
- **Start from assistant**: The assistant makes the first message when starting a conversation

[Live Conversation](../apps/chat-apps.md#live-conversation) and [Language Practice](../apps/language-apps.md#language-practice) manage audio themselves: **Auto speech** and **Easy submit** are hidden there, and **Start from assistant** decides whether the AI speaks first.

## Speech Panel :id=speech-settings-panel

The panel is under the system settings, in **Current settings**. During a conversation, **Speech Settings** below the message box opens the same settings with **Auto speech**.

![Speech panel](../assets/images/figures/speech-panel.svg)

1. **Speech-to-Text Model**: the model that writes down what you say.
2. **Text-to-Speech Provider**: the service that reads replies aloud.
3. The voice of the chosen provider.
4. **TTS Speed**: how fast replies are read.

!> **Note:** To use the speech feature, you need to use the Google Chrome, Microsoft Edge, or Safari browser.

This panel is not used in [Live Conversation](../apps/chat-apps.md#live-conversation) and [Language Practice](../apps/language-apps.md#language-practice): they have their own choice of voice, and of speed with a model that takes one, in their control row.

**Speech-to-Text Model**<br />
Select your preferred speech-to-text model. There are models of OpenAI, Gemini, ElevenLabs, Cohere, Mistral, xAI and Meta.

**Text-to-Speech Provider**<br />
Select the provider for speech synthesis (OpenAI, ElevenLabs, Gemini, Mistral, Grok TTS, or Web Speech API).

OpenAI reads the text with its audio model, in parts: a long reply starts playing while the rest is made. Each part is checked against what the model says it read. A part that is not read as written is asked for once more, and then left out; a notice says how many parts were left out. The model is billed for its audio output.

**Expressive Speech**<br />
When Auto speech is on and the selected TTS provider supports Expressive Speech (OpenAI, xAI Grok, ElevenLabs v3 and v4, Gemini TTS), an **Expressive Speech** badge appears beneath the provider dropdown. The speech then carries tone, pauses, laughter and the like that suit the reply; the chat shows the reply as written. Hover the badge for a description.

With Gemini TTS, the speech can include words such as "Oh," or laughter that are not in the text. For language-learning material or other uses that need the text read as written, turn Auto speech off or choose a provider without Expressive Speech.

**Text-to-Speech Voice**<br />
Select the voice for speech synthesis. Available voices depend on the selected provider.

**TTS Speed**<br />
Adjust the playback speed of synthesized speech (0.7 to 1.2). With OpenAI, the speed is applied as the audio plays, and to an audio file when it is made.

## History Tab :id=chat-history-panel

Monadic Chat keeps your chats on this computer, in `~/monadic/state`, outside the shared folder. A chat is kept from the first message you write, and each new message updates it.

What is kept of a chat: the text of its messages, the app, the model and the system prompt, the main settings (such as reasoning effort, context size and the conversation language), the [Session State](../advanced-topics/monadic-mode.md), and recent [terminal runs](ai-tools.md) with their output. Images, the contents of files on the work screen, thinking and raw tool calls are not kept. The API keys set in Monadic Chat and 1Password references are removed from what is kept, chat names included. Other secrets written in a chat, such as a password or a key that Monadic Chat does not have, are kept as written: do not paste them into a chat.

Backups of your computer (such as Time Machine) and sync services that hold `~/monadic` copy the history too. **Export Document DB** in the Actions menu does not include the history.

The **History** tab lists the kept chats, the latest activity first, and is shown while chats are kept.

- The search box finds chats by their names and by the words in them. **Show more** adds older chats.
- Each chat shows its name (or its first topic), the app, the number of messages and when it last had a new message.
- Click a chat to continue it in this tab with its messages, app, model and settings. The app's tools are set up anew, and Auto speech and Start from assistant are off for the continued chat. When the app is not there any more, the chat goes on in the Chat app of the same provider. When it has no such app, or has messages with more than one provider, it can only be read: to go on, start a new chat. The chat that was in this tab stays in the history. On a narrow window, the conversation is shown after the chat is continued.
- The **⋯** button of a chat holds **Continue**, **Name** and **Remove from the history**. **Name** gives the chat a name (up to 120 characters); press Enter to save it or Esc to cancel. A removed chat can no longer be read from Monadic Chat, and its work screen (its items and the pictures sent with its messages) is removed with it. The chat's folder in the shared folder (`conversations`) goes to your computer's trash. When the chat has a folder, the desktop app asks once in its own dialog, and **Cancel** keeps both the chat and the folder. Otherwise **Remove from the history** asks you to confirm in the row; when Monadic Chat is open in a browser without the desktop app, the folder stays (the tab says how many folders stay). Exported files and backups of your computer are not removed.
- A chat open in a tab is marked "Open in a tab" and can be neither continued nor removed from another tab. To continue or remove it, start a new chat in the tab that has it open.

### Past Chats for the AI :id=past-chats-for-the-ai

The AI can search the kept chats and read one it found. This is off by default. When an earlier chat comes up, the AI asks, and a button on its reply allows it for the rest of that chat, until the app is restarted. To allow it in every chat of the apps that can search them, turn on **Past chats, in chats** in Settings (General, **Sources the AI can use**).

- What the AI finds and reads goes to the AI provider you are using now, which may not be the one the earlier chat was with. A search gives up to five chats with a short piece of each; the AI reads only a chat a search found.
- A chat with a message to Ollama, or with an app you made, is used only while you use Ollama. A chat with a word table is never used.
- The reply shows which past chats it read. Click one to open it. Only a reference is kept: once you remove a chat from the history, its title is no longer shown, but what the AI wrote about it stays in the reply.
- After the AI has read a web page, search results, the browser or the output of code, it does not use the past chats in the same reply. Ask in your next message. A web page can still be opened after the past chats were read.
- Known API keys are replaced before the text is sent; other secrets written in a chat are not.
- Live Conversation and Language Practice do not search the past chats. Their kept chats can be found from other apps.

## Library Tab :id=library-tab

The **Library** tab lists what the [Library](../apps/knowledge-base.md) holds: the documents and conversations kept for any chat to consult. It can be searched and sorted, and a row opens the entry on the work screen (a PDF as it is, other entries as their text; the AI can read it there as any item of the work screen), shows its details, opens the chat a conversation record was made from (while that chat is in the history), or deletes it. **Import file** adds a document, and **Make a document of this chat** puts the current conversation on the work screen as a document to keep. What the tab lists is not told to the AI.

## Files Tab :id=shared-folder-panel

The **Files** tab shows what the shared folder (`~/monadic/data`) holds, one folder at a time. Click a folder to open it; use the path at the top, or the up-arrow button, to go back. Click a file to open it in the [work screen](#work-screen) (images, text files, audio, video, PDFs and Jupyter notebooks); clicking another kind of file selects it.

In the conversation and the work screen, a path in the shared folder is shown by its file name, with a dotted underline; point to it to see the whole path. Two files of the same name are shown with their folder. Text copied from the page, and what is sent to the model, keep the whole path. Code blocks, and a path that holds a word hidden with `Anonymize`, show the path as written.

Each entry shows its name, when it was last modified, its size and what it is:

- **What it is** comes from Monadic Chat's own record where it has one (the folders of chats, files named `pub_…`) and otherwise only from the entry's name, marked "(by its name)". A name does not tell whether a file is still needed. The videos and subtitles the page plays are kept by Monadic Chat outside the shared folder; files named `pub_…` in the shared folder are not used and can be moved to the trash.
- Entries Monadic Chat or your own setup reads (your scripts, apps and helpers, your Docker services, the backup of the document database) are marked with a lock and the reason.
- The folder of a chat open in a tab is marked "in use".
- Files made by Monadic Chat's own test runs (named `monadic-test-…`) are marked "Made by a test run"; names that test runs used before are marked "Possibly left by a test run".
- Links are listed as links and not followed.
- Files the system keeps are not listed: what the operating system or Jupyter leaves beside your files (such as `.DS_Store`, `Thumbs.db` and `.ipynb_checkpoints`) and Monadic Chat's own hidden files at the top of the shared folder.
- Sizes of folders are counted in the background and appear as they finish. A size shown as "≥" was counted only in part (a very large folder, or one partly unreadable).

The search box finds entries by name, the menu beside it orders them by name, modification time (**Newest first**) or size (**Largest first**; kept for the next time), and the filter button narrows the list to one kind of item or to items not modified in the last 30, 90 or 365 days. While a filter is on, a band above the list says so, with a button to clear it. **Show more** adds the next 50 entries. A line above the list says when it is loading, when the folder is empty or nothing matches, and what went wrong, what was copied or what moving to the Trash did; a result stays until you close it.

Select entries with the box before each one: Shift+click selects a range, and Cmd/Ctrl+click on a name selects it without opening it. In the list, ↑ and ↓ move, Shift+↑ and ↓ extend the selection, Space selects, Enter opens, Cmd/Ctrl+A selects all shown, and Esc clears the selection. The select button above the list holds **Select all shown**, **Select all that can be moved to the Trash** (every matching entry, shown or not), **Select test files** and **Skip folders when selecting all**. While entries are selected, a band above the list shows their count and total size, with buttons to copy the paths a chat uses for them (`/monadic/data/…`, one per line), to move them to the Trash, and to clear the selection.

The **⋯** button of an entry (or the Menu key, or Shift+F10, in the list) holds what can be done with it: open it, copy its path, show it in your file manager (in the desktop app; neither a folder nor a file is opened) and move it to the Trash.

In the desktop app, entries can be moved to the system's Trash. Only entries Monadic Chat allows are moved: entries that are kept for a reason, and the folder of a chat open in a tab and what is in it, can be selected (to copy their paths) but are not moved, and the band says how many of the selected cannot be moved. In a browser, the button is shown but cannot be used, and the band says so. Confirm in the dialog that names the count and the first items. Moved items can be put back from the Trash.

?> Monadic Chat keeps a small hidden file, `.monadic-shared-root`, in the shared folder. Do not remove it: without it, entries cannot be shown in the file manager or moved to the Trash (the list is still shown).

## AI User Feature :id=ai-user-feature

The AI User feature allows an AI to generate simulated user responses in a conversation. This enables automated conversation continuation where the AI plays the role of the user, creating follow-up messages based on the conversation context.

### How It Works

When you click **Run** (the play icon) next to the AI User provider selector in the message input area, the selected AI provider generates a response as if it were the user. The AI analyzes the recent conversation history and produces a natural follow-up question or comment that a human user might make.

### Configuration

**AI User Provider**<br />
Select, in the message input area, which AI provider generates the simulated user responses. This can be different from the main conversation's AI provider. Available providers depend on which API keys you have configured (OpenAI, Anthropic, Gemini, Cohere, Mistral, DeepSeek, Grok, Meta).

**Initial Prompt for AI User**<br />
Customize the system prompt that guides how the AI generates user responses. You can modify this to adjust the personality, focus areas, or response style of the simulated user.

### Use Cases

- **Hands-free conversation**: Continue a conversation without typing, useful during multitasking
- **Exploration**: Let the AI explore topics by generating follow-up questions automatically
- **Testing**: Test how an assistant handles various user inputs
- **Learning**: Observe how an AI might naturally continue a conversation on a topic

### Tips

- The AI User considers the last 5 messages of conversation history when generating responses
- For best results, start with a clear topic or question before using AI User
- You can use AI User multiple times in succession to create an extended automated conversation
- The generated message appears in the input field, allowing you to review and edit before sending
