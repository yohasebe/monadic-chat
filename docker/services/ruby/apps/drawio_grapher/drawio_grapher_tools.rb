require 'fileutils'
require_relative '../../lib/monadic/utils/shared_path_guard'
require_relative '../../lib/monadic/shared_tools/drawio'
require_relative '../../lib/monadic/workspace/chat_files'

module DrawIOGrapher
  include MonadicSharedTools::Drawio::Tools

  # Writes the diagram as a .drawio file in the chat's work folder
  # (Workspace::ChatFiles), whatever place filename names, and says where.
  def write_drawio_file(content:, filename: "diagram", workbench: nil)
    return "❌ Invalid filename" unless filename.is_a?(String)

    filename = "#{filename}.drawio" unless filename.end_with?(".drawio")
    app = workbench&.session&.dig(:parameters, "app_name")
    place = Monadic::Workspace::ChatFiles.for_write(filename, caller: workbench, app_name: app.to_s.empty? ? self.class.name : app)
    xml = drawio_with_cells(content)
    return NO_DIAGRAM unless xml

    guard = Monadic::Utils::SharedPathGuard
    guard.mkdir_p!(File.dirname(place.full), strict: true)
    guard.write_file!(place.full, xml, strict: true)
    return "❌ The file could not be verified at #{place.relative}." unless guard.file_stat(place.full)&.size.to_i.positive?

    "The file has been saved successfully to the shared folder as #{place.relative}."
  rescue Monadic::Workspace::ChatFiles::Refused => e
    "❌ #{e.message}"
  rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError
    "❌ The file could not be written"
  end
end
