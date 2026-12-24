# frozen_string_literal: true

module DrawIOGrapher
  ICON = "diagram"

  DESCRIPTION = {
    "en" => <<~TEXT,
      Create diagrams using Draw.io XML format.
    TEXT
    "ja" => <<~TEXT,
      Draw.io XML形式での図表作成。
    TEXT
    "zh" => <<~TEXT,
      使用Draw.io XML格式创建图表。
    TEXT
    "ko" => <<~TEXT,
      Draw.io XML 형식으로 다이어그램 생성.
    TEXT
    "es" => <<~TEXT,
      Crear diagramas usando formato XML de Draw.io.
    TEXT
    "fr" => <<~TEXT,
      Créer des diagrammes au format XML Draw.io.
    TEXT
    "de" => <<~TEXT
      Diagramme im Draw.io XML-Format erstellen.
    TEXT
  }.freeze

  # What the app adds to the system prompt of Chat. How the tool is called is
  # said with the tool (MonadicSharedTools::Registry).
  PROMPT = <<~'TEXT'
    ## Draw.io diagrams

    In this app you make diagrams with draw.io from what the user describes: flowcharts, UML diagrams, entity-relationship diagrams, network diagrams, org charts, mind maps, BPMN and Venn diagrams, wireframes and others.

    - Make one diagram for a request, with `preview_drawio`. Where the user gives no data to show, make a simple example
    - Work out the elements, their relations and the layout in plain words first, and write the XML only in the tool call: none in your reasoning or your reply
    - Keep the XML clean and minimal, with plain ids, and place the shapes so that neither they nor their labels overlap
  TEXT
end
