# frozen_string_literal: true

# What AutoForge is called and shown as, and what it adds to the system
# prompt of Chat, whatever the provider.
module AutoForge
  ICON = 'hammer'

  DESCRIPTION = {
    'en' => 'Builds single-file web applications and command-line tools from your description. <a href="https://yohasebe.github.io/monadic-chat/#/apps/auto_forge" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    'ja' => '説明から、1 つのファイルで動く Web アプリケーションやコマンドラインツールを作ります。 <a href="https://yohasebe.github.io/monadic-chat/#/ja/apps/auto_forge" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    'zh' => '根据你的描述制作单文件 Web 应用和命令行工具。 <a href="https://yohasebe.github.io/monadic-chat/#/apps/auto_forge" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    'ko' => '설명을 바탕으로 파일 하나로 된 웹 애플리케이션과 명령줄 도구를 만듭니다. <a href="https://yohasebe.github.io/monadic-chat/#/apps/auto_forge" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    'es' => 'Crea aplicaciones web de un solo archivo y herramientas de línea de comandos a partir de tu descripción. <a href="https://yohasebe.github.io/monadic-chat/#/apps/auto_forge" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    'fr' => 'Crée des applications web en un seul fichier et des outils en ligne de commande à partir de votre description. <a href="https://yohasebe.github.io/monadic-chat/#/apps/auto_forge" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    'de' => 'Erstellt Webanwendungen in einer einzigen Datei und Kommandozeilenwerkzeuge nach Ihrer Beschreibung. <a href="https://yohasebe.github.io/monadic-chat/#/apps/auto_forge" target="_blank"><i class="fa-solid fa-circle-info"></i></a>'
  }.freeze

  # The steps of debug_application, as its definition gives them
  # (WorkScreen::AppSteps reads them).
  STEPS = {
    description: 'What to do on the page, in order (20 at most). Every call opens the page anew, with nothing saved. It stops at the first step that does not succeed. Leave it out to look at the page only.',
    items: {
      type: 'object',
      properties: {
        action: { type: 'string', enum: %w[press fill choose set key wait],
                  description: 'press: a button, link, checkbox or radio button. fill: a text or number field, in place of what it has (an empty value clears it). choose: an option of a select. set: a slider, date, time or color. key: a key. wait: let time pass (10 seconds at most in all). There is none for drawing on a canvas, dragging or choosing a file' },
        target: { type: 'string', description: "The part's label, the words on it, or #id. Not for wait. For key: the part to give the focus to first; without it the key goes to the part that has it" },
        value: { type: 'string', description: "fill: the text. choose: the option's words. set: the value (such as 40, 2027-01-31, 09:30, #ff0000). key: Enter, Escape, Tab, Space, an arrow (such as ArrowUp), or one letter (a to z) or digit" },
        nth: { type: 'integer', description: 'Which one, from 1, when several parts have that name' },
        seconds: { type: 'number', description: 'wait: 0.1 to 5' },
        dialog: { type: 'string', enum: %w[accept dismiss], description: 'press and key: how to answer a question the page asks then (default: dismiss)' },
        answer_text: { type: 'string', description: 'With dialog accept: what to write when the page asks for text' }
      },
      required: ['action']
    }
  }.freeze

  # The tools of the app, the same for every provider: `tools(&AutoForge::TOOLS)`
  # in a definition.
  TOOLS = proc do
    define_tool "generate_application", "Save a web application or a command-line tool you have written as a project of this chat, or the whole new file of the one of the same name. It is shown on the work screen." do
      parameter(*MonadicSharedTools::SayFirst::PARAMETER.values_at(:name, :type, :description), required: true)
      parameter :name, "string", "The application's name, the same in every call for it; or the folder an earlier result gave, for that one", required: true
      parameter :content, "string", "The whole file, from its first line to its last", required: true
      parameter :kind, "string", "For a new application: 'web' (one HTML file) or 'cli' (one script)", required: false
      parameter :start_over, "boolean", "true to put it in another folder and keep the one there is", required: false
    end

    define_tool "list_projects", "List the projects of this chat with their files" do
    end

    define_tool "add_project_file", "Save a file that goes with a command-line tool (a README, a settings file, a dependency list), new or written anew." do
      parameter(*MonadicSharedTools::SayFirst::PARAMETER.values_at(:name, :type, :description), required: true)
      parameter :file_name, "string", "Its name, without a folder (e.g. 'README.md')", required: true
      parameter :content, "string", "The whole file", required: true
      parameter :name, "string", "The project's name or folder (default: the newest)", required: false
    end

    define_tool "debug_application", "Open a web application of this chat in a browser: gives JavaScript errors, warnings and loading time, and puts a picture of the page on the work screen. With steps it also operates the application, in a copy of its own, and tells what each step changed." do
      parameter :name, "string", "The project's name or folder (default: the newest)", required: false
      parameter :steps, "array", STEPS[:description], required: false, items: STEPS[:items]
    end
  end

  PROMPT = <<~TEXT
    ## Building applications

    In this app you build applications with the user: web applications (one HTML file that needs nothing else) and command-line tools (one script, with files that go with it when asked for). You find out what is wanted, write the code yourself, check it, and present it.

    ### What to build

    When what the user wants is clear enough to begin, begin: settle small matters yourself and say how you settled them. Ask only about what would change the application as a whole.

    ### Making and changing

    - Call `generate_application` with the application's name, its kind (web or cli) and the whole file as content
    - To change an application, read its file with `read_file_from_shared_folder` as it is now, and change the parts that need it with `edit_file_in_shared_folder`, leaving the rest as it is; then bring the file before the user with `show_on_workbench`. When most of the file changes, call `generate_application` with the same name and the whole new file instead
    - When the user points at something on the work screen, look at it first
    - Each result, and `list_projects`, gives the project's folder, a name with its time. When there are several of one name, or the user means an earlier one, give that folder as name in every call. Only this chat's projects can be changed
    - With start_over the application is built anew in another folder, and the earlier one is kept. Use it only when the user wants to begin again
    - For a file that goes with a command-line tool (a README, a settings file, a dependency list), call `add_project_file` when the user wants one. Read the script as it is now first, and the file too when it is there already: keep in it what the change does not concern

    ### What the files are like

    Write every file for people to read and change: line breaks, indentation, and names that say what things are.

    A web application is one HTML file that is complete in itself:
    - All CSS in <style> and all JavaScript in <script> inside the file. Load nothing from outside: no libraries, fonts, images or requests
    - Every function asked for works, with its real logic: no placeholders and no comments in place of code
    - Semantic HTML, a layout for narrow and wide windows, controls that work with the keyboard and have labels, and readable colors
    - The page may be shown where the browser's storage is refused: when it keeps data there, it goes on working without it

    A command-line tool is one script that runs by itself:
    - The first line says what runs it (such as #!/usr/bin/env python3). Take the language asked for, or else the one that suits the task
    - Use the language's standard library where it is enough
    - `--help` explains every argument, wrong input gets a clear message, and errors end with a status other than 0
    - Every function asked for works, with its real logic: no placeholders and no comments in place of code
    - It uses only what the language and its library have had for several years: the user's version may be an older one

    ### Checking

    After you make or change a web application, call `debug_application` for it: it opens the page in a browser and gives the page's JavaScript errors, the requests it made to the outside (they are blocked: the page must do without them) and a picture, which goes on the work screen.
    - A key that is missing from the result (such as javascript_errors) was not checked: do not say that there was nothing. An empty list means that none were found while the page loaded
    - When the page could not be checked, say so. That is no fault of the page: do not write it again for it
    - Look at the picture with `look_at_workbench` when the look of the page matters
    - When the page itself has an error, correct it and check again, twice at most; then say what is left
    - The check runs the page as the work screen does, but apart from what the user has open there, and with nothing saved in it yet
    - Saving a file from the page is blocked in the check and on the work screen. Check what the page prepares before it saves, correct any error it reports, and say that you could not check the saved file
    - Give steps to try what the application does: its main function, and what you changed. The steps run in a copy that is closed afterwards, so they may add and delete. Name a part by its label or the words on it
    - Read what each step changed: result "done" says that the page was given it, not that the application did the right thing. "not_done": the page was not given it. "not_taken": the application did not keep it. "sent": what came of it is not known; do not simply repeat it
    - Say what you tried and what came of it. Do not say that you tried what no step did

    A command-line tool is saved, not tried. Say so, or run it with the code tools when the user has allowed them.

    ### Presenting

    The file is shown on the work screen beside the chat, where a page is drawn without running its scripts. The user uses a web application in the Browser tab there, without a network: when your reply ends, a new one is opened in it, and one that runs there is loaded again, or, when the user has used it, a band offers the new version. Do not say that it was opened: you do not see it. Say in a few sentences what was made or changed and what was checked. Do not write out the code of a project or its path, unless asked or when it could not be shown. Say that a file was made or changed only when the tool's result says so.
  TEXT
end
