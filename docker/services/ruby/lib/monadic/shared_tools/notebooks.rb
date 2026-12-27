# frozen_string_literal: true

require 'digest'
require 'json'
require 'securerandom'
require_relative '../workspace/notebook_run'
require_relative '../workspace/notebooks'
require_relative '../workspace/packages'
require_relative '../workbench/chat_output'
require_relative '../workbench/look'
require_relative '../utils/secret_redactor'
require_relative '../utils/shared_path_guard'

module MonadicSharedTools
  # Making a Jupyter notebook in the chat's folder (work/) and changing it,
  # each run from the top in a new kernel (Workspace::NotebookRun) where the
  # user allowed running code (CodeRunConsent). Cells are numbered from 1, as
  # the work screen and look_at_workbench number them. A notebook the user
  # brought is read (look_at_workbench), never changed or run.
  module Notebooks
    # What the tools are made of, apart from them: an app takes the tools as
    # its own methods.
    module Work
      class Refused < StandardError; end

      Files = Monadic::Workspace::Notebooks
      Packages = Monadic::Workspace::Packages
      Run = Monadic::Workspace::NotebookRun
      Guard = Monadic::Utils::SharedPathGuard

      TYPES = %w[code markdown].freeze
      ACTIONS = %w[replace insert_after delete].freeze
      CELLS = 200
      SOURCE_CHARS = 200_000
      # Characters of the outputs told to the model with the result.
      TOLD_CHARS = 12_000
      # Files the cells left that are shown on the work screen.
      SHOWN_FILES = 20
      KERNEL = { 'kernelspec' => { 'display_name' => 'Python 3', 'language' => 'python', 'name' => 'python3' } }.freeze
      REFUSALS = [Refused, Files::Refused, Packages::Unavailable].freeze

      module_function

      def app_of(session)
        session && session.dig(:parameters, 'app_name')
      end

      # Yields the chat's Python environment, or nil when nothing is to run.
      def in_chat(workbench, tool, run:, &block)
        return Packages.with_env(workbench, tool, &block) if run

        Packages.check!(workbench, tool)
        yield nil
      end

      # A list the model gave, also when it wrote it as JSON text.
      def list_of(value, what)
        value = JSON.parse(value) if value.is_a?(String)
        raise Refused, "#{what} must be a list of objects." unless value.is_a?(Array) && value.all?(Hash)

        value.map { |entry| entry.transform_keys(&:to_s) }
      rescue JSON::ParserError
        raise Refused, "#{what} must be a list of objects."
      end

      def cells_from(cells)
        cells = list_of(cells, 'cells')
        raise Refused, 'Give at least one cell.' if cells.empty?

        within_limits(cells.map { |cell| cell_from(cell) })
      end

      def cell_from(entry)
        type = (entry['type'] || entry['cell_type']).to_s
        raise Refused, "The type of a cell is one of: #{TYPES.join(', ')}." unless TYPES.include?(type)
        raise Refused, 'A cell needs its source.' unless entry['source'].is_a?(String)

        source = type == 'markdown' ? jupyter_math(entry['source']) : entry['source']
        cell = { 'cell_type' => type, 'id' => SecureRandom.hex(4), 'metadata' => {}, 'source' => source }
        type == 'code' ? cell.merge('execution_count' => nil, 'outputs' => []) : cell
      end

      # Where no math is looked for: fenced code (to its closing fence or the
      # end), code spans and addresses (as in markdown-renderer.js).
      CODE = /^ {0,3}(?<fence>`{3,}|~{3,})[^\n]*(?:.*?\n {0,3}\k<fence>[`~]*[ \t]*$|.*\z)|(?<ticks>`+)(?!`).*?(?<!`)\k<ticks>(?!`)/m
      ADDRESS = %r{\]\((?:[A-Za-z][A-Za-z0-9+.-]*:|[/#.<])(?:\\.|[^()\\\n]|\((?:\\.|[^()\\\n])*\))*\)|<[A-Za-z][A-Za-z0-9+.-]*:[^<>\s]*>|(?<!\{)\bhttps?://[!-;=?-~]+}
      NOT_MATH = Regexp.union(CODE, ADDRESS)
      INLINE_MATH = /(?<!\\)\\\(\s*([^$\n]+?)\s*\\\)/
      BLOCK_MATH = /(?<!\\)\\\[([^$]+?)\\\]/m

      # Math outside code in the marks Jupyter draws: $...$ and $$...$$ for
      # \(...\) and \[...\].
      def jupyter_math(text)
        out = +''
        rest = text
        while (code = NOT_MATH.match(rest))
          out << dollars(code.pre_match) << code[0]
          rest = code.post_match
        end
        out << dollars(rest)
      end

      def dollars(prose)
        prose.gsub('\\)\\(', '\\) \\(').gsub(INLINE_MATH) { "$#{Regexp.last_match(1)}$" }
             .gsub(BLOCK_MATH) { "$$#{Regexp.last_match(1)}$$" }
      end

      def within_limits(cells)
        raise Refused, "A notebook holds #{CELLS} cells at most." if cells.size > CELLS
        if cells.sum { |cell| cell['source'].is_a?(Array) ? cell['source'].sum { |line| line.to_s.length } : cell['source'].to_s.length } > SOURCE_CHARS
          raise Refused, "The cells of a notebook hold #{SOURCE_CHARS} characters at most."
        end

        cells
      end

      # The path of a notebook made in the chat, by its name or path.
      def own(chat_id, name)
        path = Files.resolve(chat_id, name)
        return path if Files.in_work_dir(chat_id).include?(path)

        raise Refused, "#{File.basename(path)} was not made in this chat: it can be read (look_at_workbench), not changed or run. " \
                       'To work from it, make a new notebook with the cells needed.'
      end

      def read(path)
        notebook = JSON.parse(Guard.read_bytes!(full(path)))
        return notebook if notebook.is_a?(Hash) && notebook['cells'].is_a?(Array) && notebook['cells'].all?(Hash)

        raise Refused, "#{File.basename(path)} is not a notebook that can be changed."
      rescue JSON::ParserError, Guard::InvalidPath, SystemCallError
        raise Refused, "#{File.basename(path)} could not be read."
      end

      # [the notebook with the changes, the place (from 0) of the first cell
      # from which code differs, or nil]. The numbers of all the changes are
      # those of the notebook as it was.
      def changed(notebook, changes)
        cells = notebook['cells']
        put = Hash.new { |hash, key| hash[key] = [] }
        own = {}
        changes.each do |change|
          action, number = change.values_at('action', 'cell')
          raise Refused, "The action of a change is one of: #{ACTIONS.join(', ')}." unless ACTIONS.include?(action)

          first = action == 'insert_after' ? 0 : 1
          unless number.is_a?(Integer) && number.between?(first, cells.size)
            raise Refused, "A change names a cell by its number, #{first} to #{cells.size} for #{action}."
          end
          next put[number] << cell_from(change) if action == 'insert_after'
          raise Refused, "Cell #{number} is changed twice." if own.key?(number)

          own[number] = action == 'delete' ? :gone : replaced(cells[number - 1], cell_from(change))
        end

        out = []
        touched = nil
        (0..cells.size).each do |number|
          if number.positive?
            old = cells[number - 1]
            now = own.fetch(number, old)
            touched ||= out.size if own.key?(number) && [old, now].any? { |cell| cell.is_a?(Hash) && cell['cell_type'] == 'code' }
            out << now unless now == :gone
          end
          put[number].each do |cell|
            touched ||= out.size if cell['cell_type'] == 'code'
            out << cell
          end
        end
        raise Refused, 'A notebook keeps at least one cell.' if out.empty?

        [with_ids(notebook.merge('cells' => within_limits(out))), touched]
      end

      # The new cell in the place of the old one, which it is still.
      def replaced(old, new)
        kept = { 'id' => old['id'], 'metadata' => old['metadata'] }.compact
        new.merge(kept)
      end

      # A notebook of a format before 4.5 has no cell ids.
      def with_ids(notebook)
        return notebook if notebook['nbformat'].to_i > 4 || notebook['nbformat_minor'].to_i >= 5

        notebook.merge('cells' => notebook['cells'].map { |cell| cell.except('id') })
      end

      def clear_from(notebook, place)
        notebook['cells'].drop(place).each do |cell|
          cell.merge!('execution_count' => nil, 'outputs' => []) if cell['cell_type'] == 'code'
        end
      end

      # Saves the notebook, runs it when there is an env, saves what the run
      # gave and shows it. What the model is told.
      def saved(notebook, path, env, workbench, did)
        clear_from(notebook, 0) if env
        kept = write(path, notebook)
        return told(path, did, workbench, 'It was not run.') unless env

        dir = File.dirname(path)
        before = files_in(dir)
        result = Run.call(notebook, dir: dir, env: env)
        left = files_in(dir).reject { |file, digest| before[file] == digest || file == path }.keys
        if result.notebook
          unless Digest::SHA256.hexdigest(Guard.read_bytes!(full(path))) == kept
            raise Refused, "#{path} was changed by something else while it ran, so what the run gave was not saved. Run it again."
          end

          write(path, result.notebook)
        end
        told(path, did, workbench, state_of(result), left: left, notebook: result.notebook)
      rescue Guard::InvalidPath, SystemCallError => e
        raise Refused, "The notebook could not be saved (#{e.class})."
      end

      # Writes the notebook; the digest of what was written.
      def write(path, notebook)
        bytes = "#{JSON.pretty_generate(notebook)}\n"
        Guard.write_file!(full(path), bytes, sync_dir: true, strict: true)
        Digest::SHA256.hexdigest(bytes)
      end

      def full(path)
        File.join(Files.root, path)
      end

      # { path => digest } of the plain files of a folder.
      def files_in(dir)
        Dir.children(File.join(Files.root, dir)).reject { |name| name.start_with?('.') }.sort.each_with_object({}) do |name, files|
          path = File.join(dir, name)
          next unless Guard.file_stat(full(path))

          files[path] = Guard.read_file!(full(path)) { |io| Digest::SHA256.new.tap { |sum| sum << io.readpartial(1 << 16) until io.eof? }.hexdigest }
        rescue Guard::InvalidPath, SystemCallError, IOError
          next
        end
      end

      def state_of(result)
        cell = result.cell ? "cell #{result.cell}" : 'a cell'
        said = case result.state
               when :ran then 'It was run from the top in a new kernel and every cell ran.'
               when :raised then "It was run from the top in a new kernel: #{cell} raised an error, and the cells after it did not run. " \
                                 'Correct it with change_notebook.'
               when :over_time then "The run was stopped at #{cell}: the cells may take #{Run::CELLS_SECONDS} seconds together."
               when :died then "The kernel ended at #{cell} (it may have run out of memory), and the cells after it did not run."
               else "It could not be run. #{result.detail}".strip
               end
        result.cut ? "#{said} The output was too long and was cut." : said
      end

      def told(path, did, workbench, state, left: [], notebook: nil)
        shown = left.first(SHOWN_FILES).map { |file| Monadic::Workbench::ChatOutput.show(file, workbench) }
        seen = Monadic::Workbench::ChatOutput.show(path, workbench)
        lines = ["The notebook was #{did}. #{state}"]
        lines << "What the cells gave: #{outputs_of(notebook)}" if notebook
        unless left.empty?
          where = shown.all? && left.size <= SHOWN_FILES ? ' (on the work screen too)' : ''
          lines << "Files its cells left beside it#{where}:\n#{left.map { |file| "- #{file}" }.join("\n")}"
        end
        lines << Monadic::Workbench::ChatOutput.said('The notebook', path, shown: seen)
        lines.join("\n\n")
      end

      # The outputs by cell, as look_at_workbench gives them.
      def outputs_of(notebook)
        cells = Monadic::Workbench::Look::Notebook.read(JSON.generate(notebook), limit: Float::INFINITY)[:cells]
        chars = 0
        given = cells.filter_map { |cell| cell.slice('cell', 'outputs', 'outputs_left_out') if cell['outputs'] || cell['outputs_left_out'] }
        kept = given.take_while { |cell| (chars += JSON.generate(cell).length) <= TOLD_CHARS }
        text = kept.empty? && given.empty? ? 'no output' : JSON.generate(kept)
        text += ' The rest is in the notebook: read it with look_at_workbench.' if kept.size < given.size
        Monadic::Utils::SecretRedactor.redact_values(text)
      rescue Monadic::Workbench::Look::Refused => e
        e.message
      end
    end

    def make_notebook(name:, cells:, run: true, session: nil, workbench: nil)
      made = Work.cells_from(cells)
      Work.in_chat(workbench, 'make_notebook', run: run != false) do |env|
        path = Work::Files.create(workbench.chat_id, app_name: Work.app_of(session), name: name)
        notebook = JSON.parse(Work::Files::EMPTY).merge('metadata' => Work::KERNEL, 'cells' => made)
        Work.saved(notebook, path, env, workbench, 'made')
      end
    rescue *Work::REFUSALS => e
      "Error: #{e.message}"
    end

    def change_notebook(notebook:, changes: [], run: nil, session: nil, workbench: nil)
      changes = Work.list_of(changes, 'changes')
      raise Work::Refused, 'There is no chat to keep the notebook in.' unless workbench&.chat_id

      path = Work.own(workbench.chat_id, notebook)
      changed, touched = Work.changed(Work.read(path), changes)
      run = changes.empty? || !touched.nil? if run.nil?
      Work.in_chat(workbench, 'change_notebook', run: run) do |env|
        # What code after a change gave before it is no longer its result.
        Work.clear_from(changed, touched) if touched
        Work.saved(changed, path, env, workbench, 'changed')
      end
    rescue *Work::REFUSALS => e
      "Error: #{e.message}"
    end
  end
end
