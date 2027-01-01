# Auto Forge

Auto Forge builds single-file web applications and command-line tools from your description. The model you chat with plans the work, writes the code and checks it.

Auto Forge is available with OpenAI, Anthropic (Claude), DeepSeek, Google Gemini, Meta, xAI (Grok), Mistral, and Ollama. It needs the API key of the provider you use; with Ollama, a model that can call tools.

## What It Makes

- **Web applications**: one HTML file with the CSS and JavaScript inside it, which runs in the browser without a server and loads nothing from outside
- **Command-line tools**: a standalone script in Python, Ruby, Node.js, or another language suited to the task. On request, Auto Forge also writes files that go with it, such as a README, a settings file, or a dependency list (`requirements.txt` or `Gemfile`)

Examples of web applications: calculators, to-do lists that keep their data in the browser, timers, drawing canvases, memory games, Markdown editors, and color palette generators. Examples of command-line tools: data converters (CSV, JSON, XML), backup helpers, log analyzers, and file organizers.

## How to Use

1. Select **Auto Forge** under the provider you want to use, and describe what you want to build: its name, what it does, and its features. Auto Forge settles small matters itself and tells you how; it asks only about what would change the whole
2. Auto Forge says what it is about to make and writes the code. A complex application can take a few minutes. The file is shown on the [work screen](../basic-usage/web-interface.md#work-screen)
3. A new web application normally opens in the **Browser** tab when the reply ends, and you can use it there ([Using a Web Application](#using-a-web-application)); the **Files** tab draws the page without running its scripts
4. Ask for changes to improve it or add features. You can also mark a place on the work screen and say what to change there

Auto Forge has the tools of [Chat](chat-apps.md) as well: it can look at files on the work screen, search the web, draw diagrams, and, once you allow it, run code.

### Modifying and Starting Over

To change an application, ask for the changes using the same application name. Auto Forge changes the parts that need it in the latest version of that project in the chat. When the change cannot be completed, the application stays as it was. To build it again from scratch under the same name, ask for a fresh start; a new project folder is created.

Before a turn changes a project, the project is kept as it was. Delete that turn and the project goes back to how it was before it; delete the turn that made the project and the whole project moves to the `trash` folder of the chat's folder. When you stop a reply, what its finished tools changed stays with the stopped reply; delete the turn to take it back.

To see the projects of the chat, ask Auto Forge to list them.

### Using a Web Application

A new application normally opens in the **Browser** tab when the reply that made it ends. **Run in the browser** on its file opens it at any time. It runs in the chat's browser on the [work screen](../basic-usage/web-interface.md#work-screen-browser), where you click and type in it as on any page. Its name is shown above it, with buttons to load it again, to go to the web page the browser showed, and to close it.

- The application runs without a network: it cannot connect to the internet or to your own network, download files, or open windows.
- What it stores in the browser (`localStorage`) stays when you load it again and is gone when you close it or the browser closes.
- When a reply that changed the application ends, the new version is loaded if the application is in front and you have not used it. Once you have clicked, typed or scrolled in it, or answered its dialog, it stays as it is, also after you stop operating it. So does an application behind a web page. **There is a new version** is then shown above the application: press **Load it** to switch. What was on the page is lost whenever a version is loaded. An application that loads itself again stays at the version it was opened with.
- When deleting a message puts back the file of the application, the version before is loaded or offered in the same way. When it removes the file, the application is closed.
- A new application does not open by itself when you have used the one that runs, when you stopped the reply, while the browser shows a page on a local or private network, or after you took the browser off the work screen.
- The AI sees the application when it looks at the browser. Only you operate this one; the AI tries the application in a copy of its own ([Testing Web Applications](#testing-web-applications)).
- When you [mark a part of it](../basic-usage/web-interface.md#work-screen-browser), what the AI is told is there (a button, a field, a heading, with its visible text) is listed below the picture, up to 8 for a message. What you typed or chose in the application is not added as text, but the picture shows it. When nothing is listed, only the picture and the place of the mark are sent.
- When the browser closed because it was not used, and a reply then changes the application, the new version opens when the reply ends (not when you stopped the reply).

To use an application that needs a network, open its file in your own browser.

## Testing Web Applications

After it makes or changes a web application, Auto Forge opens it in Chrome in the Selenium container and gets:
- JavaScript errors and console warnings
- Requests the page makes to the outside: the page is opened without a network, so they fail
- The number of buttons, forms, and other elements on the page
- The loading time
- A screenshot of the page, shown in the [work screen](../basic-usage/web-interface.md#work-screen), where the AI can look at it

When something is wrong, Auto Forge corrects it and checks again. The check runs the application the way the work screen does, in a browser of its own with no saved data; one you have open is not touched.

In the check the AI can also operate the application: press buttons, fill in fields, choose from lists, move sliders, press keys, and answer the application's own questions. It does so without asking you, because this copy has no network and is closed afterwards. What it adds or deletes there does not reach the application you have open. The AI is told what each step changed: the text that appeared or went, the values of the fields, and errors. That text is sent to the provider of the model you chat with.

The AI cannot choose files, draw on a canvas, or drag, and it tries at most 20 steps at a time. Try the application yourself as well.

## Where Projects Are Saved

Projects are saved in the `auto_forge` folder of the chat's folder (`conversations/…` in the shared folder), one folder per project, named after the project with the date and time. Auto Forge changes only the projects of the chat it works in. The copies kept before a change are in the `revisions` folder of the chat's folder.

```text
conversations/<chat folder>/auto_forge/
├── TodoApp_20260127_143022/
│   └── index.html
├── Calculator_20260127_151234/
│   └── index.html
├── runtimes-lister_20260928_234449/
│   ├── runtimes_lister.py
│   └── README.md
└── ...
```

Project names can contain characters of any language.

## Tips

1. Describe the functions you want in detail
2. Start simple and add features step by step
3. Give each project a descriptive name

## Troubleshooting

- **No files appear yet**: writing the code can take a few minutes for a complex application. Wait until the reply ends
- **"Selenium container is not running"**: the Selenium container starts with Monadic Chat. Check the console for errors at startup, and restart Monadic Chat
- **"Project not found"**: ask Auto Forge to list the projects of the chat and use the exact project name
