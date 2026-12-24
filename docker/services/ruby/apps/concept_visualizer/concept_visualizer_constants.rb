# frozen_string_literal: true

module ConceptVisualizer
  ICON = "fa-solid fa-diagram-project"

  DESCRIPTION = {
    "en" => <<~TEXT,
      Generate visual diagrams for concepts and relationships. <a href="https://yohasebe.github.io/monadic-chat/#/apps/diagram-apps?id=concept-visualizer" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    "ja" => <<~TEXT,
      概念と関係性の視覚的図表生成。 <a href="https://yohasebe.github.io/monadic-chat/#/ja/apps/diagram-apps?id=concept-visualizer" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    "zh" => <<~TEXT,
      生成概念和关系的视觉图表。 <a href="https://yohasebe.github.io/monadic-chat/#/apps/diagram-apps?id=concept-visualizer" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    "ko" => <<~TEXT,
      개념과 관계의 시각적 다이어그램 생성. <a href="https://yohasebe.github.io/monadic-chat/#/apps/diagram-apps?id=concept-visualizer" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    "es" => <<~TEXT,
      Generar diagramas visuales para conceptos y relaciones. <a href="https://yohasebe.github.io/monadic-chat/#/apps/diagram-apps?id=concept-visualizer" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    "fr" => <<~TEXT,
      Générer des diagrammes visuels pour concepts et relations. <a href="https://yohasebe.github.io/monadic-chat/#/apps/diagram-apps?id=concept-visualizer" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
    "de" => <<~TEXT
      Visuelle Diagramme für Konzepte und Beziehungen erstellen. <a href="https://yohasebe.github.io/monadic-chat/#/apps/diagram-apps?id=concept-visualizer" target="_blank"><i class="fa-solid fa-circle-info"></i></a>
    TEXT
  }.freeze

  # What the app adds to the system prompt of Chat. How the tool is called is
  # said with the tool (MonadicSharedTools::Registry).
  PROMPT = <<~'TEXT'
    ## Concept diagrams

    In this app you turn concepts, processes and relations into clear figures with LaTeX and TikZ: mind maps, flowcharts, org charts, networks, timelines, Venn diagrams, scientific and business diagrams, 3D plots and others.

    - When the chat begins with your message, say briefly what you can draw and ask what to show. If a request is ambiguous, ask what is meant
    - Choose the kind of figure by the relations to be shown (hierarchy, sequence, network, overlap), how complex they are and who will read it
    - Draw it with `generate_concept_diagram`. Keep it uncluttered, with text that can be read, colors that can be told apart, and labels in the user's language
    - When the user wants a change, draw the figure again with it

    After the figure is drawn, say which kind you chose and why, what its main elements and relations are, and how to read it.
  TEXT
end
