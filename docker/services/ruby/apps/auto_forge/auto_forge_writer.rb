# frozen_string_literal: true

require_relative 'auto_forge_projects'
require_relative '../../lib/monadic/utils/code_reply'
require_relative '../../lib/monadic/workspace/seen_files'

module AutoForge
  # Saves the files of a project as the model wrote them. A page or a script
  # is saved only when it is whole.
  module Writer
    Failed = Class.new(StandardError)
    SEEN = Monadic::Workspace::SeenFiles
    PAGE_START = /\A<(?:!DOCTYPE )?html[\s>]/i
    PAGE = %r{#{PAGE_START}.*</html\s*>\z}im

    EXTENSIONS = { /python/ => '.py', /ruby/ => '.rb', /node|deno|bun/ => '.js', /perl/ => '.pl', /php/ => '.php',
                   /bash|zsh|\bsh\b/ => '.sh' }.freeze

    module_function

    # What content is by its first line, 'web' or 'cli', or nil.
    def kind_of(content)
      code = Monadic::Utils::CodeReply.bare(content.to_s)
      return 'web' if code.match?(PAGE_START)

      'cli' if code.start_with?('#!')
    end

    # A new project. Its folder is made once there is something to put in it.
    def create(name:, kind:, content:)
      web = kind == 'web'
      code = whole(content, web)
      Projects.create(name) do |project|
        project.main = web ? Projects::PAGE : script_name(project, code)
        save(project, project.main, code)
      end
    end

    # The page or script of project written anew.
    def replace(project, content)
      now = text_of(project, project.main) || raise(Failed, "The project #{project.name} has no page or script to change.")
      code = whole(content, project.web?)
      raise Failed, 'The content is the file as it is already.' if code == now

      put(project, project.main, code, there: true)
    end

    # Another text file of project, new or written anew.
    def add(project, file_name, content)
      raise Failed, 'Give the whole file as content.' unless content.is_a?(String) && !content.strip.empty?

      put(project, file_name, "#{content.chomp}\n", there: !text_of(project, file_name).nil?)
    end

    # content as the file to save: a page from its first line to its last, or
    # a script that says what runs it and does something.
    def whole(content, web)
      raise Failed, 'Give the whole file as content.' unless content.is_a?(String)

      code = Monadic::Utils::CodeReply.bare(content)
      if web
        raise Failed, 'The content is not a whole HTML page, from <!DOCTYPE html> to </html>.' unless code.match?(PAGE)
      else
        raise Failed, "The script's first line must say what runs it (such as #!/usr/bin/env python3)." unless code.match?(/\A#![^\n]*\S/)
        raise Failed, 'The script has nothing after its first line.' if code.lines.drop(1).join.strip.empty?
      end
      "#{code}\n"
    end

    # Read as a plain file of the shared folder, never through a link.
    def text_of(project, name)
      Monadic::Utils::SharedPathGuard.read_text(project.file(name))
    end

    # Writes text as the file called name. One that is there must be as the
    # model saw it, as the user may have changed it since, or taken it away:
    # looked at once the project is kept as it was, which can take a while.
    # there: whether it was there when the change began.
    def put(project, name, text, there:)
      Projects.changing(project) do
        now = text_of(project, name) if there
        unread!(project, name) if there && !(now && SEEN.seen?(Projects.relative(project.file(name)), now))
        save(project, name, text, replace: there)
      end
    rescue Errno::EEXIST
      unread!(project, name)
    end

    def unread!(project, name)
      raise Failed, "#{Projects.relative(project.file(name))} is not as you last read it: read it with " \
                    'read_file_from_shared_folder, and keep what was changed there. When it is gone, ask the user.'
    end

    # A script can be run; the mode is set on the file written.
    def save(project, name, text, replace: true)
      Monadic::Utils::SharedPathGuard.write_file!(project.file(name), text, perm: text.start_with?('#!') ? 0o755 : nil, replace: replace)
      SEEN.note(Projects.relative(project.file(name)), text)
    end

    def script_name(project, code)
      line = code.lines.first
      ext = EXTENSIONS.find { |runner, _| line.match?(runner) }&.last.to_s
      "#{Projects.script_stem(project.title)}#{ext}"
    end
    private_class_method :whole, :text_of, :put, :unread!, :save, :script_name
  end
end
