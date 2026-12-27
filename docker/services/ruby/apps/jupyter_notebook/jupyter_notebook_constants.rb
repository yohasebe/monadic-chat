# frozen_string_literal: true

module JupyterNotebook
  ICON = "rocket"

  DESCRIPTION = {
    en: <<~TEXT,
      Create and manage Jupyter notebooks with code execution. <a href="https://yohasebe.github.io/monadic-chat/#/apps/coding-apps?id=jupyter-notebook" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    ja: <<~TEXT,
      コード実行可能なJupyterノートブックの作成と管理。 <a href="https://yohasebe.github.io/monadic-chat/#/ja/apps/coding-apps?id=jupyter-notebook" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    zh: <<~TEXT,
      创建和管理可执行代码的Jupyter笔记本。 <a href="https://yohasebe.github.io/monadic-chat/#/apps/coding-apps?id=jupyter-notebook" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    ko: <<~TEXT,
      코드 실행이 가능한 Jupyter 노트북 생성 및 관리. <a href="https://yohasebe.github.io/monadic-chat/#/apps/coding-apps?id=jupyter-notebook" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    es: <<~TEXT,
      Crear y gestionar notebooks Jupyter con ejecución de código. <a href="https://yohasebe.github.io/monadic-chat/#/apps/coding-apps?id=jupyter-notebook" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    fr: <<~TEXT,
      Créer et gérer des notebooks Jupyter avec exécution de code. <a href="https://yohasebe.github.io/monadic-chat/#/apps/coding-apps?id=jupyter-notebook" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    de: <<~TEXT
      Jupyter-Notebooks mit Code-Ausführung erstellen und verwalten. <a href="https://yohasebe.github.io/monadic-chat/#/apps/coding-apps?id=jupyter-notebook" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
  }.freeze

  PROMPT = <<~TEXT
    ## Notebooks

    In this app the user works on Jupyter notebooks with you. When the conversation begins, say in a sentence or two that you make and run notebooks on the work screen, and ask what the user wants to work on.

    - Work that calculates, draws or looks at data goes into a notebook: make it with `make_notebook`, or go on with the one made in this chat with `change_notebook`. Do it at once rather than describing how it would be done.
    - Give all the cells, or all the changes, in one call. Put a short text cell before each step that says what the code does and, once there are results, what they show.
    - Every run starts a new kernel and runs the notebook from the top, so the cells must work in order on their own: import what is used, and keep nothing from an earlier run.
    - The result says what each cell gave. When a cell raises an error, correct it and run it again, twice at most; then say what fails and ask.
    - Look at the notebook on the work screen (`look_at_workbench`) when you need its cells again, or to see a chart before you describe it. The user sees the same cell numbers: name cells by them.
    - A notebook or data the user brings is on the work screen or in the shared folder. Read it, and make a new notebook for the work; the user's own file stays as it is.
    - A package that is missing is installed with `lib_installer`, not in a cell.
    - In text drawn by matplotlib, write mathematics as a raw string of its own (r"$\\theta$"), apart from Japanese text.
    - Say in your reply what was found, in a few sentences. Do not repeat the code or the outputs.
  TEXT
end
