require_relative '../../lib/monadic/adapters/latex_helper'
require_relative '../../lib/monadic/workbench/chat_output'

# Shared tools for Concept Visualizer (provider-independent)
module ConceptVisualizerTools
  include LatexHelper

  # Compiles $1.tex (written beside it) in the working directory into
  # $1.svg with latex and dvisvgm. A fixed script: the name is its first
  # argument, nothing is spliced into it.
  CONCEPT_COMPILE = <<~'BASH'
    base="$1"

    # Check if LaTeX is available
    if ! command -v latex >/dev/null 2>&1; then
      echo "ERROR: LaTeX is not installed in the Python container."
      echo "Please rebuild the Python container with the updated Dockerfile."
      exit 1
    fi

    # Verify required packages are available
    echo "Verifying LaTeX packages..."
    MISSING_PACKAGES=""

    # Check for essential packages
    for package in tikz.sty pgf.sty tikz-3dplot.sty pgfplots.sty; do
      if ! kpsewhich $package >/dev/null 2>&1; then
        MISSING_PACKAGES="$MISSING_PACKAGES $package"
      fi
    done

    if [ -n "$MISSING_PACKAGES" ]; then
      echo "ERROR: Missing LaTeX packages:$MISSING_PACKAGES"
      echo "Please rebuild the Python container with the updated Dockerfile."
      exit 1
    else
      echo "All required LaTeX packages are available."
    fi

    # Ensure the file is UTF-8 encoded
    file ${base}.tex
    iconv -f UTF-8 -t UTF-8 -c ${base}.tex -o ${base}_clean.tex
    mv ${base}_clean.tex ${base}.tex

    # Debug: Check the generated LaTeX file
    echo "Checking LaTeX file content..."
    if [ -f ${base}.tex ]; then
      echo "First 10 lines of LaTeX file:"
      head -n 10 ${base}.tex
      echo "---"
    else
      echo "Error: LaTeX file was not created"
    fi


    # Function to compile LaTeX
    compile_latex() {
      local tex_file=$1
      local attempt=$2
      echo "Compilation attempt $attempt..."
      latex -interaction=nonstopmode "$tex_file" 2>&1 | tee ${tex_file%.tex}_compile.log
      return $?
    }

    # Always use latex + dvisvgm for consistent SVG output
    # XeLaTeX + pdf2svg can produce incompatible SVG files
    if false; then
      # Disabled XeLaTeX path
      echo "XeLaTeX path disabled for SVG compatibility"
    else
      # Use latex + dvisvgm for CJK languages or as fallback
      echo "Using latex + dvisvgm for compilation..."

      # First compilation attempt
      compile_latex ${base}.tex 1

      # Check if compilation was successful
      if [ $? -ne 0 ]; then
        echo "LaTeX compilation failed. Analyzing errors..."

        # Attempt to fix common LaTeX errors using sed
        echo "Attempting automatic error correction..."

        # Save original file
        cp ${base}.tex ${base}_original.tex

        # Check for common errors and apply fixes
        if grep -q "I do not know the key.*tdplot_main_coords" ${base}.log; then
          echo "Fixing: tdplot_main_coords error"
          # Move tdplotsetmaincoords outside tikzpicture if needed
          if ! grep -q "\\tdplotsetmaincoords" ${base}.tex; then
            sed -i 's/\\begin{tikzpicture}\[.*tdplot_main_coords/\\tdplotsetmaincoords{70}{110}\n\\begin{tikzpicture}[/' ${base}.tex
          else
            sed -i 's/\[tdplot_main_coords.*\]/[]/' ${base}.tex
          fi
        fi

        if grep -q "Undefined control sequence.*\\plot3" ${base}.log; then
          echo "Fixing: plot3 command"
          sed -i 's/\\draw\[\(.*\)\] plot3\[/\\draw[\1] plot[/g' ${base}.tex
          sed -i 's/plot3\[/plot[/g' ${base}.tex
        fi

        if grep -q "Undefined control sequence.*\\U\|\\V\|\\R\|\\r" ${base}.log; then
          echo "Fixing: undefined variables"
          # Fix variable declarations in plot commands
          sed -i 's/variable=\\U/variable=\\t/g' ${base}.tex
          sed -i 's/variable=\\V/variable=\\s/g' ${base}.tex
          # Fix usage in expressions - more careful replacement
          sed -i 's/{\\U\*/{\\t\*/g' ${base}.tex
          sed -i 's/{\\V\*/{\\s\*/g' ${base}.tex
          sed -i 's/(\\U\*/(\\t\*/g' ${base}.tex
          sed -i 's/(\\V\*/(\\s\*/g' ${base}.tex
        fi

        if grep -q "Environment axis undefined" ${base}.log; then
          echo "Fixing: Missing pgfplots package"
          # Add pgfplots if not present
          if ! grep -q "\\usepackage{pgfplots}" ${base}.tex; then
            sed -i '/\\usepackage{tikz}/a\\usepackage{pgfplots}\n\\pgfplotsset{compat=1.18}' ${base}.tex
          fi
        fi

        # Fix nested tikzpicture environments
        if grep -q "\\begin{tikzpicture}.*\\begin{tikzpicture}" ${base}.tex; then
          echo "Fixing: Nested tikzpicture environments"
          # Remove inner tikzpicture begin/end
          perl -i -0pe 's/\\begin{tikzpicture}(.*?)\\begin{tikzpicture}/\\begin{tikzpicture}$1/gs' ${base}.tex
          perl -i -0pe 's/\\end{tikzpicture}(.*?)\\end{tikzpicture}/\\end{tikzpicture}$1/gs' ${base}.tex
        fi

        # Show what changed
        if ! diff -q ${base}_original.tex ${base}.tex > /dev/null; then
          echo "Applied fixes to LaTeX file:"
          diff ${base}_original.tex ${base}.tex | head -20
        fi

        # Second compilation attempt with fixed code
        compile_latex ${base}.tex 2

        if [ $? -ne 0 ]; then
          echo "Compilation still failed after fixes. Showing error log:"
          tail -n 30 ${base}.log
        fi
      fi

      if [ -f ${base}.dvi ]; then
        echo "DVI created, converting to editable SVG..."

        # Convert DVI to SVG with proper settings
        # Use simpler options for better compatibility
        echo "Converting DVI to SVG..."
        # Set encoding to UTF-8 for proper character handling
        export LANG=en_US.UTF-8
        export LC_ALL=en_US.UTF-8
        dvisvgm --bbox=min --precision=3 ${base}.dvi -o ${base}.svg 2>&1

        # Check if SVG was created and has content
        if [ -f ${base}.svg ] && [ -s ${base}.svg ]; then
          echo "SVG file created successfully"
          # Add XML declaration if missing (sometimes needed for proper rendering)
          if ! head -n 1 ${base}.svg | grep -q "<?xml"; then
            echo "Adding XML declaration to SVG..."
            echo '<?xml version="1.0" encoding="UTF-8"?>' > ${base}_temp.svg
            cat ${base}.svg >> ${base}_temp.svg
            mv ${base}_temp.svg ${base}.svg
          fi
        fi
      fi
    fi

    if [ -f ${base}.svg ]; then
      echo "Successfully generated diagram!"

      # Check SVG content
      echo "SVG file preview (first 10 lines):"
      head -n 10 ${base}.svg

      # Only the SVG and its LaTeX source stay in the run folder
      rm -f ${base}.aux ${base}.dvi ${base}.pdf ${base}.log ${base}_original.tex

      # Show SVG statistics
      echo "Diagram statistics:"
      file_size=$(stat -c%s ${base}.svg 2>/dev/null || stat -f%z ${base}.svg)
      echo "- File size: $(numfmt --to=iec-i --suffix=B $file_size 2>/dev/null || echo "${file_size} bytes")"
      echo "- Path elements: $(grep -c '<path' ${base}.svg || echo 0)"
      echo "- Text elements: $(grep -c '<text' ${base}.svg || echo 0)"
    else
      echo "Error: Failed to generate diagram"
      echo "LaTeX log:"
      cat ${base}.log 2>/dev/null || echo "No log file found"
      rm -f ${base}.* ${base}_*
      exit 1
    fi
  BASH

  # Compiles the TikZ in the Python container, in a run folder of the
  # chat's folder (conversations/<folder>/artifacts/j_<id>/), which keeps
  # the SVG and its LaTeX source; the SVG is shown on the work screen.
  def generate_concept_diagram(diagram_type:, tikz_code:, title:, language: "english", session: nil, workbench: nil)
    return "❌ TikZ code is required." if tikz_code.to_s.empty?
    return "❌ Diagram type is required." if diagram_type.to_s.empty?
    
    # Decode HTML entities in TikZ code
    tikz_code = decode_html_entities(tikz_code)
    
    # Check if TikZ code is a complete LaTeX document or just TikZ code
    is_complete_document = tikz_code.include?("\\documentclass") && tikz_code.include?("\\begin{document}")
    
    # Ensure TikZ code contains actual TikZ commands
    unless tikz_code.include?("\\begin{tikzpicture}") || tikz_code.include?("\\tikz") || tikz_code.include?("\\Tree")
      return "❌ Invalid TikZ code. Code must contain TikZ commands (\\begin{tikzpicture}, \\tikz, or \\Tree)."
    end

    timestamp = Time.now.to_i.to_s
    sanitized_type = diagram_type.gsub(/[^a-zA-Z0-9]/, '_').downcase
    base_filename = "concept_#{sanitized_type}_#{timestamp}"
    
    # Generate complete LaTeX document with TikZ code
    if is_complete_document
      # If already a complete document, extract just the TikZ content
      tikz_content = extract_tikz_content(tikz_code)
      latex_code = generate_complete_latex(tikz_content, language, diagram_type)
    else
      # If just TikZ code, wrap it properly
      latex_code = generate_complete_latex(tikz_code, language, diagram_type)
    end
    
    app_name = (session && session.dig(:parameters, "app_name")) || self.class.name
    job = Monadic::Workbench::ChatOutput.run_folder(session: session, workbench: workbench, app_name: app_name)
    return "❌ The diagram could not be kept: there is no chat folder to keep it in." unless job

    run_dir = File.join(Monadic::Utils::Environment::CONTAINER_DATA_PATH, job[:relative])

    # The LaTeX source is written in the run folder; a fixed script compiles
    # it there, given only the file's name (made here, of plain characters).
    begin
      Monadic::Utils::SharedPathGuard.write_file!(File.join(job[:path], "#{base_filename}.tex"), latex_code, replace: false)
    rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError
      Monadic::Workbench::ChatOutput.drop_if_empty(job)
      return "Error generating diagram: the LaTeX source could not be written."
    end
    run_text = send_command(command: ["bash", "-c", CONCEPT_COMPILE, "bash", base_filename], container: "python",
                            chdir: run_dir, timeout: 180, log: false).to_s

    svg = File.join(job[:relative], "#{base_filename}.svg")
    unless run_text.include?("Successfully generated") && Monadic::Workspace::Folders.real_path(svg)
      Monadic::Workbench::ChatOutput.drop_if_empty(job)
      return "Error generating diagram: #{run_text}"
    end

    shown = Monadic::Workbench::ChatOutput.show(svg, workbench)
    "#{Monadic::Workbench::ChatOutput.said('The diagram', svg, shown: shown)} " \
      "Its LaTeX source is #{File.join(job[:relative], "#{base_filename}.tex")}."
  end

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

  private
  
  # Note: decode_html_entities method is now provided by LatexHelper module
  
  def extract_tikz_content(latex_code)
    # Extract TikZ content from a complete LaTeX document
    # Look for content between \begin{tikzpicture} and \end{tikzpicture}
    if match = latex_code.match(/\\begin\{tikzpicture\}.*?\\end\{tikzpicture\}/m)
      match[0]
    else
      # If no tikzpicture found, return original code
      latex_code
    end
  end

  def generate_complete_latex(tikz_code, language, diagram_type)
    # Determine if we need CJK support
    needs_cjk = ["japanese", "chinese", "korean", "ja", "zh", "ko"].include?(language.to_s.downcase)
    
    # Add necessary TikZ libraries based on diagram type
    tikz_libraries = determine_tikz_libraries(diagram_type)
    
    if needs_cjk
      # LaTeX with CJK support
      # Remove dvips driver option for better SVG compatibility
      <<~LATEX
        \\documentclass[tikz,border=10pt]{standalone}
        \\usepackage{CJKutf8}
        \\usepackage{tikz}
        #{tikz_libraries}
        \\usepackage{xcolor}
        \\begin{document}
        \\begin{CJK}{UTF8}{min}
        #{tikz_code}
        \\end{CJK}
        \\end{document}
      LATEX
    else
      # Standard LaTeX for non-CJK languages
      <<~LATEX
        \\documentclass[tikz,border=10pt]{standalone}
        \\usepackage{tikz}
        #{tikz_libraries}
        \\usepackage{xcolor}
        \\usepackage[utf8]{inputenc}
        \\begin{document}
        #{tikz_code}
        \\end{document}
      LATEX
    end
  end
  
  def determine_tikz_libraries(diagram_type)
    libraries = []
    
    case diagram_type.downcase
    when /mindmap|mind/
      libraries << "\\usetikzlibrary{mindmap,trees,shadows}"
    when /flow|process/
      libraries << "\\usetikzlibrary{shapes.geometric,arrows.meta,positioning,shadows}"
    when /network|graph/
      libraries << "\\usetikzlibrary{graphs,positioning}"
      # Graph drawing library can cause issues with dvisvgm
      # Use simpler graph layouts instead
    when /timeline/
      libraries << "\\usetikzlibrary{arrows.meta,positioning,decorations.pathreplacing}"
    when /venn/
      libraries << "\\usetikzlibrary{shapes.geometric}"
    when /tree|hierarchy|org/
      libraries << "\\usetikzlibrary{trees,positioning,shadows,arrows.meta}"
    when /uml|class/
      libraries << "\\usetikzlibrary{shapes.multipart,positioning,arrows.meta}"
    when /circuit/
      libraries << "\\usetikzlibrary{circuits.logic.US,circuits.ee.IEC}"
    when /chem|molecule/
      libraries << "\\usepackage{chemfig}"
    when /matrix/
      libraries << "\\usetikzlibrary{matrix,positioning}"
    when /3d|three.*dimensional|scatter|plot/i
      # 3D plotting libraries
      libraries << "\\usetikzlibrary{3d,perspective}"
      libraries << "\\usepackage{pgfplots}"
      libraries << "\\pgfplotsset{compat=1.18}"
      libraries << "\\usepackage{tikz-3dplot}"
      libraries << "\\usetikzlibrary{plotmarks}"
    else
      # Default libraries for general diagrams
      libraries << "\\usetikzlibrary{shapes,arrows.meta,positioning,shadows,patterns}"
    end
    
    # Common libraries often needed
    libraries << "\\usetikzlibrary{calc,fit,backgrounds}"
    
    libraries.join("\n        ")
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