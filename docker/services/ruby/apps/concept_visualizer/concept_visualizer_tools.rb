require_relative '../../lib/monadic/shared_tools/tikz'

# The tools of Concept Visualizer (provider-independent)
module ConceptVisualizerTools
  include MonadicSharedTools::Tikz::Tools

  def list_diagram_examples(category: nil)
    examples = {
      "business" => [
        "SWOT Analysis - Strengths, Weaknesses, Opportunities, Threats matrix",
        "Business Model Canvas - Key partners, activities, resources, value propositions",
        "Organizational Chart - Company hierarchy and reporting structure",
        "Process Flow - Business process mapping with decision points",
        "Stakeholder Map - Relationships between different stakeholders"
      ],
      "education" => [
        "Concept Map - Relationships between key concepts in a subject",
        "Learning Path - Sequential steps in a learning journey",
        "Bloom's Taxonomy - Hierarchical learning objectives",
        "Mind Map - Central topic with branching subtopics",
        "Venn Diagram - Overlapping concepts or categories"
      ],
      "science" => [
        "Molecular Structure - Chemical bonds and atomic arrangements",
        "Food Web - Energy flow in an ecosystem",
        "Cell Diagram - Organelles and cellular components",
        "Physics Diagram - Forces, vectors, and motion",
        "Evolutionary Tree - Species relationships and common ancestors",
        "3D Scatter Plot - Three-dimensional data visualization",
        "3D Surface Plot - Mathematical functions in 3D space"
      ],
      "technology" => [
        "System Architecture - Components and their interactions",
        "Network Topology - Computers, servers, and connections",
        "Database Schema - Tables, relationships, and keys",
        "UML Diagram - Classes, objects, and methods",
        "Data Flow - Information movement through a system"
      ],
      "general" => [
        "Timeline - Chronological sequence of events",
        "Flowchart - Decision-making process with branches",
        "Hierarchy - Tree structure with parent-child relationships",
        "Cycle Diagram - Repeating processes or lifecycles",
        "Matrix Diagram - Two-dimensional relationship grid"
      ]
    }
    
    if category && examples.key?(category.downcase)
      selected = examples[category.downcase]
      output = "## #{category.capitalize} Diagram Examples\n\n"
      selected.each { |example| output += "- #{example}\n" }
    else
      output = "## Available Diagram Categories\n\n"
      examples.keys.each do |cat|
        output += "### #{cat.capitalize}\n"
        examples[cat].first(2).each { |example| output += "- #{example}\n" }
        output += "- ... and more\n\n"
      end
    end
    
    output + "\nYou can ask me to create any of these diagrams by describing what you want to visualize!"
  end
end

# OpenAI version uses shared tools
class ConceptVisualizerOpenAI < MonadicApp
  include OpenAIHelper
  include ConceptVisualizerTools
end

# Claude version uses shared tools
class ConceptVisualizerClaude < MonadicApp
  include ClaudeHelper
  include ConceptVisualizerTools
end