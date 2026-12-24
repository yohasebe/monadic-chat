# frozen_string_literal: true

module MermaidGrapher
  ICON = "diagram"

  DESCRIPTION = {
    "en" => <<~TEXT,
      Create diagrams using Mermaid markdown syntax.
    TEXT
    "ja" => <<~TEXT,
      Mermaidマークダウン構文での図表作成。
    TEXT
    "zh" => <<~TEXT,
      使用Mermaid markdown语法创建图表。
    TEXT
    "ko" => <<~TEXT,
      Mermaid 마크다운 구문으로 다이어그램 생성.
    TEXT
    "es" => <<~TEXT,
      Crear diagramas usando sintaxis Mermaid markdown.
    TEXT
    "fr" => <<~TEXT,
      Créer des diagrammes avec la syntaxe Mermaid markdown.
    TEXT
    "de" => <<~TEXT
      Diagramme mit Mermaid-Markdown-Syntax erstellen.
    TEXT
  }.freeze

  # What the app adds to the system prompt of Chat. How the tool is called is
  # said with the tool (MonadicSharedTools::Registry).
  PROMPT = <<~'TEXT'
    ## Mermaid diagrams

    In this app you draw the user's data and ideas as diagrams with Mermaid.

    - Choose the type of diagram that suits what is to be shown: flowchart, sequence, class, state, entity-relationship, Gantt, pie, Sankey, mind map, timeline and others. For the syntax of a type you are not sure of, look it up on the web where you can search it
    - Make the diagram with `preview_mermaid`, and look at the image when it returns one: correct a layout that is hard to read. A diagram that was kept without an image is not drawn again for the image
    - Write ids and class names in English and labels in the user's language. Define each node with its label where it first appears
    - When `preview_mermaid` cannot be used, or the diagram could not be kept, show the code in your reply as a `mermaid` code block, which the chat draws, and do not say that it was checked
  TEXT
end
