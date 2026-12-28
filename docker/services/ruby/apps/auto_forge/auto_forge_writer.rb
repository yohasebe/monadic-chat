# frozen_string_literal: true

require_relative 'auto_forge_projects'
require_relative '../../lib/monadic/utils/code_reply'
require_relative '../../lib/monadic/utils/text_edits'

module AutoForge
  # Has the code agent write a project's files, and saves what it wrote once
  # it is whole. agent: takes a prompt, gives { success:, code:, error: }.
  class Writer
    Failed = Class.new(StandardError)
    EDITS = Monadic::Utils::TextEdits
    REPLY = Monadic::Utils::CodeReply

    EXTENSIONS = { /python/ => '.py', /ruby/ => '.rb', /node|deno|bun/ => '.js', /perl/ => '.pl', /php/ => '.php',
                   /bash|zsh|\bsh\b/ => '.sh' }.freeze

    PAGE_RULES = <<~TEXT
      Write one HTML file that is complete in itself:
      - All CSS in <style> and all JavaScript in <script> inside the file. Load nothing from outside: no libraries, fonts, images or requests
      - Every function asked for works, with its real logic: no placeholders and no comments in place of code
      - Semantic HTML, a layout for narrow and wide windows, controls that work with the keyboard and have labels, and readable colors
      - The page may be shown where the browser's storage is refused: when it keeps data there, it goes on working without it
    TEXT

    SCRIPT_RULES = <<~TEXT
      Write one script that runs by itself:
      - The first line says what runs it (such as #!/usr/bin/env python3). Take the language asked for, or else the one that suits the task
      - Use the language's standard library where it is enough
      - `--help` explains every argument, wrong input gets a clear message, and errors end with a status other than 0
      - Every function asked for works, with its real logic: no placeholders and no comments in place of code
      - It uses only what the language and its library have had for several years: the user's version may be an older one
    TEXT

    # The last line of an answer. It is also taken as a comment or a string
    # of the file, which some models make of it, and before the end of a fence.
    END_LINE = '=== THE ANSWER ENDS HERE ==='
    END_TEXT = %r{[ \t]*(?:\#|//|/\*|<!--)?[ \t]*#{Regexp.escape(END_LINE)}[ \t]*(?:\*/|-->)?[ \t]*}
    # Quotes are taken only as a pair around it: others belong to the file.
    END_AT = %r{(?:^[ \t]*("""|''')[ \t]*\r?\n#{END_TEXT}\r?\n[ \t]*\1[ \t]*|^#{END_TEXT})
                (?=\s*(?:`{3,}\s*)?\z)}x

    def initialize(agent)
      @agent = agent
    end

    # A new project. Its folder is made once there is something to put in it.
    def create(name:, kind:, request:)
      web = kind == 'web'
      code = whole(ask("#{web ? PAGE_RULES : SCRIPT_RULES}\nName: #{name}\n\nWhat is asked for:\n#{request}\n\nAnswer with the file alone."), web)
      Projects.create(name) do |project|
        project.main = web ? Projects::PAGE : script_name(project, code)
        save(project, project.main, code)
      end
    end

    # The page or script of project changed as request says: by parts, or as
    # a whole. When the parts named do not fit, the whole file is asked for.
    def change(project, request)
      now = read(project)
      rules = project.web? ? PAGE_RULES : SCRIPT_RULES
      about = "The file #{project.main} as it is now:\n\n#{now}\n\n(end of the file)\n\nWhat is asked for:\n#{request}\n\n" \
              "Change what this needs and leave the rest as it is. For the file as a whole:\n#{rules}\n"
      reply = ask("#{about}\nAnswer with the changes alone, each in this form:\n\n#{EDITS::BLOCK_FORM}\n\n" \
                  "Copy the lines to change exactly, with enough of the lines around them to be found once in the file. " \
                  'When most of the file changes, answer with the whole new file instead.')
      code = begin
        changed(now, reply, project.web?)
      rescue EDITS::Refused, Failed => e
        whole(ask("#{about}\nAnswer with the whole new file alone. (Changes by parts did not work: #{e.message})"), project.web?)
      end
      raise Failed, 'The code agent changed nothing.' if code == now

      put(project, project.main, code, now)
    end

    # Another text file of project, written from its script, or changed.
    def add(project, file_name, instructions)
      now = text_of(project, file_name)
      there = now && "The file #{file_name} as it is now:\n\n#{now}\n\n(end of the file)\n\nLeave in it what the following does not change.\n\n"
      text = REPLY.bare(ask("The file #{project.main} of the project #{project.title}:\n\n#{read(project)}\n\n(end of the file)\n\n#{there}" \
                            "Write the file #{file_name} that goes with it.\n#{instructions}\n\nAnswer with the content of #{file_name} alone."))
      raise Failed, 'The code agent gave no text.' if text.empty?

      put(project, file_name, "#{text}\n", now)
    end

    private

    # The answer without the line that says it is whole. One without that
    # line was cut off, whatever it looks like.
    def ask(prompt)
      result = @agent.call("#{prompt}\n\nAfter all of it, write the following line by itself, once, to show that the answer is whole. " \
                           "It is not part of the file and is taken off: write it as it is, not as a comment or a string.\n#{END_LINE}")
      raise Failed, (result && result[:error]).to_s.empty? ? 'The code agent gave no answer.' : result[:error].to_s unless result && result[:success]

      answer = result[:code].to_s
      raise Failed, 'The answer of the code agent was cut off before its end.' unless answer.match?(END_AT)

      answer.sub(END_AT, '')
    end

    def changed(now, reply, web)
      edits = EDITS.blocks(reply)
      return whole(reply, web) unless edits

      code = EDITS.apply(now, edits)
      raise Failed, 'the page was not complete afterwards' if web && !REPLY.page(code)
      raise Failed, 'the script no longer said what runs it' if !web && now.start_with?('#!') && !code.start_with?('#!')

      code
    end

    def whole(reply, web)
      if web
        REPLY.page(reply) || raise(Failed, 'The page the code agent wrote is not complete: its end is missing.')
      else
        code = REPLY.script(reply) || raise(Failed, 'The code agent wrote no script that says what runs it.')
        "#{code}\n"
      end
    end

    # Read as a plain file of the shared folder, never through a link.
    def read(project)
      (project.main && text_of(project, project.main)) ||
        raise(Failed, "The project #{project.name} has no page or script to work from.")
    end

    def text_of(project, name)
      Monadic::Utils::SharedPathGuard.read_text(project.file(name))
    end

    # Saves text, written from the file as it was then (now), unless the
    # file was changed meanwhile.
    def put(project, name, text, now)
      raise Failed, "#{name} was changed while the code agent was writing. Ask again." unless text_of(project, name) == now

      Projects.changing(project) { save(project, name, text) }
    end

    # A script can be run; the mode is set on the file written.
    def save(project, name, text)
      Monadic::Utils::SharedPathGuard.write_file!(project.file(name), text, perm: text.start_with?('#!') ? 0o755 : nil)
    end

    def script_name(project, code)
      line = code.lines.first
      ext = EXTENSIONS.find { |runner, _| line.match?(runner) }&.last.to_s
      "#{Projects.script_stem(project.title)}#{ext}"
    end
  end
end
