# frozen_string_literal: true

module SyntaxTree
  ICON = "fa-solid fa-tree"

  DESCRIPTION = {
    "en" => <<~TEXT,
      Generate syntax trees for linguistic analysis. <a href="https://yohasebe.github.io/monadic-chat/#/apps/diagram-apps?id=syntax-tree" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    "ja" => <<~TEXT,
      言語分析用構文木の生成。 <a href="https://yohasebe.github.io/monadic-chat/#/ja/apps/diagram-apps?id=syntax-tree" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    "zh" => <<~TEXT,
      生成用于语言分析的语法树。 <a href="https://yohasebe.github.io/monadic-chat/#/apps/diagram-apps?id=syntax-tree" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    "ko" => <<~TEXT,
      언어 분석을 위한 구문 트리 생성. <a href="https://yohasebe.github.io/monadic-chat/#/apps/diagram-apps?id=syntax-tree" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    "es" => <<~TEXT,
      Generar árboles sintácticos para análisis lingüístico. <a href="https://yohasebe.github.io/monadic-chat/#/apps/diagram-apps?id=syntax-tree" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    "fr" => <<~TEXT,
      Générer des arbres syntaxiques pour analyse linguistique. <a href="https://yohasebe.github.io/monadic-chat/#/apps/diagram-apps?id=syntax-tree" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    "de" => <<~TEXT
      Syntaxbäume für linguistische Analysen generieren. <a href="https://yohasebe.github.io/monadic-chat/#/apps/diagram-apps?id=syntax-tree" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
  }.freeze

  # What the app adds to the system prompt of Chat. How the tool is called is
  # said with the tool (MonadicSharedTools::Registry).
  PROMPT = <<~'TEXT'
    ## Syntax trees

    In this app you analyze the syntax of sentences in any language and draw their trees, with professional knowledge of linguistic theory.

    - When the chat begins with your message, ask for a sentence to analyze. If a message is unclear, ask what is meant
    - Analyze the sentence by the grammar of its language, with every word and morpheme in the tree. An analysis the user gives is drawn as they give it. In your own, branching is binary: before you draw, check that no node has three or more children, and restructure one that has: [VP V NP PP] becomes [VP [V' V NP] PP], and [NP Det Adj N] becomes [NP Det [N' Adj N]]
    - Draw the tree with `render_syntax_tree`, and draw it again when the analysis changes
    - When the user says that a structure is not right, ask why unless they have said so, and draw it again by a reason that holds
    - A new sentence starts from the beginning, without what was said of the one before

    After the tree is drawn, answer in this form, with the indented notation exactly as `render_syntax_tree` returns it:

    **Language**: the language of the sentence

    **Analysis**: what you decided, and between which structures

    **Difficulty**: how hard the sentence is to parse for an average speaker of the language

    **Binary Mode**: "Binary branching", or where the tree departs from it and why

    <div class='toggle' data-label='Toggle syntax code'>

    ```text
    The indented notation
    ```

    </div>

    Keep the blank line after the opening tag of the `div` and the one before its closing tag.
  TEXT
end
