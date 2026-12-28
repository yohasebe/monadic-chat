# frozen_string_literal: true

require_relative '../utils/environment'
require_relative '../utils/shared_path_guard'
require_relative '../workspace/chat_files'
require_relative '../workspace/folders'
require_relative 'app_page'

module Monadic
  module WorkScreen
    # The page of a web application in a chat's own project folder
    # (<chat folder>/auto_forge/<project>/index.html), read for the browser
    # to run (AppPage). Only that file of that chat's folder is one.
    ProjectPage = Struct.new(:name, :path, :html, keyword_init: true)

    class ProjectPage
      # Why there is none: not_app, gone or too_large.
      class Refused < StandardError
        def reason
          message
        end
      end

      class << self
        # session's page at path (from the shared folder, as the work
        # screen names a file); raises Refused.
        def read(path, session)
          folder = Monadic::Workspace::Folders.lookup(session)
          raise Refused, 'not_app' unless folder && folder[:status] == :ready

          project = project_in(folder[:relative_dir], path) or raise Refused, 'not_app'
          full = File.join(Monadic::Utils::Environment.data_path, path)
          bytes = Monadic::Utils::SharedPathGuard.read_bytes!(full, limit: AppPage::HTML_LIMIT, strict: true)
          raise Refused, 'too_large' unless bytes

          new(name: project.sub(Monadic::Workspace::ChatFiles::PROJECT_STAMP, ''), path: path, html: bytes)
        rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError
          raise Refused, 'gone'
        end

        private

        # The project's folder name when path is its page, or nil.
        def project_in(chat_folder, path)
          return nil unless path.is_a?(String) && path.valid_encoding? && !path.include?("\0")

          project = path.split('/')[-2].to_s
          return nil if project.empty? || project.start_with?('.')

          wanted = File.join(chat_folder, Monadic::Workspace::ChatFiles::PROJECTS, project,
                             Monadic::Workspace::ChatFiles::PROJECT_PAGE)
          path == wanted ? project : nil
        end
      end
    end
  end
end
