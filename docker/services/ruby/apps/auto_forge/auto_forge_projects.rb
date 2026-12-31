# frozen_string_literal: true

require_relative '../../lib/monadic/utils/environment'
require_relative '../../lib/monadic/utils/shared_path_guard'
require_relative '../../lib/monadic/workspace/chats'
require_relative '../../lib/monadic/workspace/chat_files'
require_relative '../../lib/monadic/workspace/folders'
require_relative '../../lib/monadic/workspace/request_context'
require_relative '../../lib/monadic/workbench/made'
require_relative '../../lib/monadic/workbench/revision'

module AutoForge
  # The projects of the chat the reply runs for, each a folder of its own:
  # <chat folder>/auto_forge/<name>_<time>/. The turn that makes a project
  # records it as made (Workbench::Made), so deleting that turn moves it to
  # the chat's trash; a turn that changes one keeps it as it was first
  # (Workbench::Revision), so deleting that turn puts it back.
  module Projects
    DIRNAME = Monadic::Workspace::ChatFiles::PROJECTS
    PAGE = Monadic::Workspace::ChatFiles::PROJECT_PAGE
    STAMP = Monadic::Workspace::ChatFiles::PROJECT_STAMP
    # What a script's file name ends with.
    SCRIPTS = %w[.py .rb .js .pl .php .sh].freeze
    UNSAFE = %r{[<>:"|?*\\/\x00-\x1f\x7f]}

    class Refused < StandardError; end

    # name: the folder's, which tells it from others of the same title.
    # path: in full. main: the file name of the page or the script, or nil.
    Project = Struct.new(:name, :path, :main, keyword_init: true) do
      def title
        name.sub(STAMP, '')
      end

      def web?
        main == PAGE
      end

      def kind
        web? ? 'web' : 'cli'
      end

      def file(name = main)
        File.join(path, name)
      end
    end

    module_function

    # The chat the reply runs for, { id:, epoch: }, or nil.
    def current_chat
      Monadic::Workspace::Chats.work_chat(nil)
    end

    # The chat's projects, the newest first.
    def all
      Dir.glob(File.join(base, '*')).select { |path| File.directory?(path) && !File.symlink?(path) }
         .sort_by { |path| [File.basename(path)[STAMP].to_s, File.basename(path)] }.reverse
         .map { |path| Project.new(name: File.basename(path), path: path, main: main_file(path)) }
    end

    # The newest project called name (with or without its time), or nil.
    def find(name)
      wanted = [name.to_s.strip, safe_name(name)].map { |text| text.unicode_normalize(:nfc) }
      all.find { |project| [project.name, project.title].any? { |own| wanted.any? { |text| own.unicode_normalize(:nfc).casecmp?(text) } } }
    end

    # A new project called name, made by the running reply. The block writes
    # its file; when it fails, nothing is left of the project.
    def create(name)
      # In UTC: the time in the name orders the projects, and a local clock can go back
      folder = "#{safe_name(name)}_#{Time.now.utc.strftime('%Y%m%d_%H%M%S')}"
      project = Project.new(name: folder, path: File.join(base, folder))
      raise Refused, "A project named #{folder} is in this chat already." if File.exist?(project.path)

      Monadic::Workbench::Made.making(request_id, relative(project.path), chat_id: current_chat[:id]) do
        Monadic::Utils::SharedPathGuard.mkdir_p!(project.path)
        yield project
      rescue StandardError
        abandon(project)
        raise
      end
      project
    rescue Monadic::Workbench::Made::NotRecorded => e
      raise Refused, e.message
    end

    # The running reply changes project in the block.
    def changing(project, &write)
      Monadic::Workbench::Revision.changing(request_id, relative(project.path), chat_id: current_chat[:id], &write)
      project
    rescue Monadic::Workbench::Revision::NotKept => e
      raise Refused, e.message
    end

    # The running reply made path (from the shared folder) in a project
    # without changing it: a picture of its page.
    def made(path)
      Monadic::Workbench::Made.add(request_id, path, chat_id: current_chat&.dig(:id))
    end

    # Whether a file called name would be taken for the script of project.
    def as_script?(project, name)
      SCRIPTS.include?(File.extname(name).downcase) && File.basename(name, '.*').casecmp?(File.basename(project.main.to_s, '.*'))
    end

    # path from the shared folder.
    def relative(path)
      path.delete_prefix("#{Monadic::Utils::Environment.data_path}/")
    end

    # name as a file name of any language.
    def safe_name(name)
      safe = name.to_s.strip.gsub(UNSAFE, '_').gsub(/\.{2,}/, '_').gsub(/_{2,}/, '_').gsub(/\A[._]+|[._]+\z/, '')
      safe.empty? ? 'app' : safe[0, 80]
    end

    # title as the name of a script, without what comes after the dot.
    def script_stem(title)
      stem = title.downcase.gsub(/[^\p{L}\p{N}]+/, '_').gsub(/\A_+|_+\z/, '')
      stem.empty? ? 'app' : stem
    end

    # The folder of the chat's projects.
    def base
      chat = current_chat
      raise Refused, 'Projects are kept in the folder of a chat, and there is no chat now.' unless chat

      folder = Monadic::Workspace::Folders.ensure_for_chat!(chat[:id], app_name: 'AutoForge')
      raise Refused, "The chat's folder is missing." unless folder[:status] == :ready

      path = File.join(Monadic::Utils::Environment.data_path, folder[:relative_dir], DIRNAME)
      raise Refused, "The folder of the chat's projects is a link." if File.symlink?(path)

      path
    rescue Monadic::Workspace::Folders::Unavailable, Monadic::Workspace::Ledger::Unreadable => e
      raise Refused, e.message
    end

    # The page, or the script: the one called as the project first, then one
    # that says what runs it.
    def main_file(path)
      return PAGE if File.file?(File.join(path, PAGE))

      title = script_stem(File.basename(path).sub(STAMP, ''))
      scripts = Dir.children(path).filter_map do |name|
        file = File.join(path, name)
        next if name.start_with?('.') || !File.file?(file) || File.symlink?(file)

        runs = File.binread(file, 2) == '#!'
        [File.basename(name, '.*').downcase == title ? 0 : 1, runs ? 0 : 1, name] if runs || SCRIPTS.include?(File.extname(name).downcase)
      end
      scripts.min&.last
    end

    def request_id
      Monadic::Workspace::RequestContext.current&.request_id
    end

    def abandon(project)
      Monadic::Utils::SharedPathGuard.remove_tree!(project.path)
    rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError
      nil
    end
    private_class_method :base, :main_file, :request_id, :abandon
  end
end
