# frozen_string_literal: true

require 'nokogiri'
require_relative '../utils/shared_path_guard'
require_relative '../workbench/chat_output'

module MonadicSharedTools
  # An editable draw.io diagram on the work screen: the tool of the
  # `drawio` group (Registry) and of the DrawIO Grapher app.
  module Drawio
    module Tools
      # Template for a valid minimal Draw.io diagram
      MINIMAL_TEMPLATE = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <mxfile host="app.diagrams.net" modified="#{Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%3NZ')}" agent="Mozilla/5.0">
          <diagram id="default-diagram" name="Page-1">
            <mxGraphModel dx="1422" dy="762" grid="1" gridSize="10" guides="1" tooltips="1" connect="1" arrows="1" fold="1" page="1" pageScale="1" pageWidth="827" pageHeight="1169" math="0" shadow="0">
              <root>
                <mxCell id="0"/>
                <mxCell id="1" parent="0"/>
                <!-- Content goes here -->
              </root>
            </mxGraphModel>
          </diagram>
        </mxfile>
      XML

      # Validates and repairs the diagram, keeps it as a .drawio file in a run
      # folder of the chat's folder and shows it on the work screen, which
      # draws it. filename is a plain name (no folder).
      def preview_drawio(content:, filename: "diagram", session: nil, workbench: nil)
        return "❌ Invalid filename" unless filename.is_a?(String)

        name = filename.strip
        name = "diagram" if name.empty?
        return "❌ The filename must be a plain name, without a folder" if name.include?("/") || name.include?("\\") || name.start_with?(".")

        name = "#{name}.drawio" unless name.end_with?(".drawio")
        xml = drawio_with_cells(content)
        return NO_DIAGRAM unless xml

        app_name = (session && session.dig(:parameters, "app_name")) || self.class.name
        job = Monadic::Workbench::ChatOutput.run_folder(session: session, workbench: workbench, app_name: app_name)
        return "❌ The diagram could not be kept: there is no chat folder to keep it in." unless job

        path = Monadic::Workbench::ChatOutput.keep(job, name, xml)
        shown = Monadic::Workbench::ChatOutput.show(path, workbench)
        Monadic::Workbench::ChatOutput.said("The diagram", path, shown: shown)
      rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError, ArgumentError
        Monadic::Workbench::ChatOutput.drop_if_empty(job)
        "❌ The diagram could not be kept"
      end

      private

      NO_DIAGRAM = '❌ No diagram could be read from the XML: it holds no cell beside the two root cells. ' \
                   'Send the whole diagram again as uncompressed draw.io XML.'

      # The checked and repaired XML, or nil when nothing of a diagram is
      # in it (no mxCell beside the two root cells), as when the repair
      # could keep none of what was sent.
      def drawio_with_cells(content)
        xml = validate_and_repair_drawio_xml(content)
        cells = Nokogiri::XML(xml).xpath('//mxCell').reject { |cell| %w[0 1].include?(cell['id'].to_s) }
        cells.empty? ? nil : xml
      rescue Nokogiri::XML::SyntaxError
        nil
      end

      # Validate and repair Draw.io XML content
      def validate_and_repair_drawio_xml(content)
        begin
          # Convert literal \n string to actual newlines (common issue with OpenAI models)
          content = content.gsub('\\n', "\n") if content.include?('\\n')

          # Parse XML to check validity
          doc = Nokogiri::XML(content) { |config| config.noblanks }

          # Check for basic Draw.io structure
          unless has_valid_drawio_structure?(doc)
            return repair_drawio_xml(content)
          end

          # If we get here, the XML is valid enough
          return content
        rescue => e
          # If there's any parsing error, try to repair
          return repair_drawio_xml(content)
        end
      end

      # Check if the XML has valid Draw.io structure
      def has_valid_drawio_structure?(doc)
        # Check for mxfile root element
        root = doc.root
        return false unless root && root.name == 'mxfile'

        # Check for at least one diagram element
        diagram = root.at_xpath('.//diagram')
        return false unless diagram
        return false unless diagram['id'] && diagram['name']

        # Check for mxGraphModel element
        graph_model = diagram.at_xpath('.//mxGraphModel')
        return false unless graph_model

        # Check for root element in the graph model
        root_cell = graph_model.at_xpath('.//root')
        return false unless root_cell

        # All checks passed
        true
      end

      # Try to repair the Draw.io XML
      def repair_drawio_xml(content)
        # Convert literal \n string to actual newlines (common issue with OpenAI models)
        content = content.gsub('\\n', "\n") if content.include?('\\n')

        # If the content appears to be just cells or partial content
        if content.include?('<mxCell') && !content.include?('<mxfile')
          # Fix common typos/errors in mxCell tags before extraction
          fixed_content = content.gsub(/<mxGeomexCell/, '<mxGeometry></mxCell')
                                 .gsub(/<\/mxGeomexCell>/, '</mxGeometry></mxCell>')

          # Use Nokogiri to cleanly extract and fix cells when possible
          begin
            fragment = Nokogiri::XML.fragment("<root>#{fixed_content}</root>")
            cells = fragment.xpath(".//mxCell").map(&:to_xml).join("\n")
          rescue => e
            # Fallback to regex if Nokogiri parsing fails
            cell_pattern = /<mxCell.*?<\/mxCell>/m
            cells = fixed_content.scan(cell_pattern).join("\n")

            # If still no cells found, try more lenient pattern
            if cells.empty?
              cell_pattern = /<mxCell.*?\/mxCell>/m
              cells = fixed_content.scan(cell_pattern).join("\n")
            end
          end

          # If no cells were found, try to salvage any XML-like content
          if cells.empty?
            # Try to extract anything that looks like XML tags
            tag_pattern = /<[^>]+>.*?<\/[^>]+>/m
            cells = fixed_content.scan(tag_pattern).join("\n")
          end

          # Insert into template
          template = MINIMAL_TEMPLATE.dup
          insertion_point = template.index('<!-- Content goes here -->')
          if insertion_point
            template.insert(insertion_point, cells)
          else
            # Fallback to simple replacement
            template.gsub!('<!-- Content goes here -->', cells)
          end

          return template
        elsif content.include?('<diagram') && !content.include?('<mxfile')
          # Content has diagram but no mxfile wrapper
          template = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<mxfile host=\"app.diagrams.net\" modified=\"#{Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%3NZ')}\" agent=\"Mozilla/5.0\">\n#{content}\n</mxfile>"
          return template
        elsif !content.include?('<?xml')
          # Missing XML declaration
          return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n#{content}"
        end

        # If we can't repair it in a specific way, return the minimal template
        return MINIMAL_TEMPLATE
      end
    end
  end
end
