# frozen_string_literal: true

require 'json'

module Monadic
  module Workbench
    module Look
      # A Jupyter notebook as a look gives it: its cells by their place in
      # the file, numbered from 1 as the work screen numbers them
      # (workbench-render.js), with what each one's last run left, as text.
      # An image is named, not given. Nothing in the notebook runs.
      module Notebook
        # Characters of a cell's source, of one output's text, and of all
        # the outputs of a cell as given (size), at most.
        SOURCE_CHARS = 20_000
        OUTPUT_CHARS = 4_000
        OUTPUTS_CHARS = 16_000
        RUNS = (0..1_000_000_000)
        TYPES = %w[code markdown raw].freeze
        IMAGES = %w[image/png image/jpeg image/gif image/webp image/svg+xml].freeze
        ANSI = /\e\[[0-9;]*[A-Za-z]/
        EMBEDDED = %r{(data:[\w.+-]+/[\w.+-]+;base64,)[A-Za-z0-9+/=]+}
        NOTE = 'The cells as saved in the file; cell is the place of a cell, as the work screen numbers it, and run ' \
               'the number of its last run. An image in an output is only named.'

        module_function

        # Whether the file at path is drawn as a notebook.
        def notebook?(path)
          Monadic::Workspace::SharedFolderPreview.render_for(path) == 'notebook'
        end

        # The cells first..last (all for nil) of the notebook in bytes, as
        # many from first as limit characters hold, one at least:
        # { cells:, first_cell:, last_cell:, total_cells:, language:,
        # truncated:, text_chars: }, or nil when the bytes are no notebook.
        def read(bytes, limit:, first: nil, last: nil)
          notebook = JSON.parse(Monadic::Workspace::SharedFolderPreview.render_text(bytes))
          cells = notebook['cells'] if notebook.is_a?(Hash)
          return nil unless cells.is_a?(Array)

          total = cells.size
          first ||= 1
          last = [last || total, total].min
          unless total.zero? || (first.between?(1, total) && last >= first)
            raise Refused.new('range_unknown', "the notebook has the cells 1 to #{total}")
          end

          chars = 0
          given = []
          (first..last).each do |number|
            cell = cell_of(cells[number - 1], number)
            chars += size(cell)
            break if given.any? && chars > limit

            given << cell
          end
          { cells: given, first_cell: given.first&.fetch('cell'), last_cell: given.last&.fetch('cell'), total_cells: total,
            language: language_of(notebook), truncated: given.size < last - first + 1, text_chars: given.sum { |cell| size(cell) }, empty: total.zero? }
        rescue JSON::ParserError
          nil
        rescue Monadic::Workspace::SharedFolderPreview::TooLarge
          raise Refused.new('too_large', 'the notebook is too large to look at')
        end

        # What the tool's result says of the cells read.
        def result(seen)
          out = { 'cells' => { 'first' => seen[:first_cell], 'last' => seen[:last_cell], 'total' => seen[:total_cells] },
                  'language' => seen[:language], 'truncated' => seen[:truncated] }.compact
          out['more'] = "Not all the cells asked for fit; look again with first_cell #{seen[:last_cell] + 1}." if seen[:truncated]
          out['empty'] = true if seen[:empty]
          out.merge('note' => NOTE, 'notebook' => seen[:cells])
        end

        # The characters a part of the result takes in it, its keys and the
        # comma after it included.
        def size(part)
          JSON.generate(part).length + 1
        end

        # The cell as given.
        def cell_of(cell, number)
          return { 'cell' => number, 'type' => 'unknown' } unless cell.is_a?(Hash)

          source, cut = head(text_of(cell['source']), SOURCE_CHARS)
          out = { 'cell' => number, 'type' => TYPES.include?(cell['cell_type']) ? cell['cell_type'] : 'unknown' }
          out['run'] = cell['execution_count'] if cell['execution_count'].is_a?(Integer) && RUNS.cover?(cell['execution_count'])
          out['source'] = source
          out['source_cut'] = true if cut
          out.merge(outputs_of(cell))
        end

        # { 'outputs', 'outputs_left_out' }, each when there is any.
        def outputs_of(cell)
          all = cell['cell_type'] == 'code' && cell['outputs'].is_a?(Array) ? cell['outputs'].grep(Hash) : []
          chars = 0
          given = all.lazy.map { |output| output_of(output) }.take_while { |output| (chars += size(output)) <= OUTPUTS_CHARS }.to_a
          out = {}
          out['outputs'] = given unless given.empty?
          out['outputs_left_out'] = all.size - given.size if given.size < all.size
          out
        end

        # Of an output's forms, as the work screen picks them: an image is
        # named with the text that goes with it; else its text; else the
        # forms it has are named.
        def output_of(output)
          case output['output_type']
          when 'stream' then said(output['name'] == 'stderr' ? 'stderr' : 'stdout', text_of(output['text']))
          when 'error' then said('error', error_text(output), from_end: true)
          else
            data = output['data'].is_a?(Hash) ? output['data'] : {}
            image = IMAGES.find { |type| data[type] }
            text = text_of(data['text/plain'] || data['text/markdown'])
            return said('image', text).merge('format' => image) if image
            return said('text', text) unless text.empty?

            { 'kind' => 'other', 'formats' => data.keys.first(5).map { |key| key.to_s[0, 80] } }
          end
        end

        # The last part of a traceback says what went wrong.
        def error_text(output)
          trace = output['traceback']
          return trace.grep(String).join("\n") if trace.is_a?(Array) && !trace.empty?

          "#{output['ename']}: #{output['evalue']}"
        end

        def said(kind, text, from_end: false)
          text = text.gsub(ANSI, '')
          text, cut = from_end ? tail(text, OUTPUT_CHARS) : head(text, OUTPUT_CHARS)
          out = { 'kind' => kind, 'text' => text }
          out['cut'] = true if cut
          out
        end

        def text_of(value)
          text = value.is_a?(Array) ? value.grep(String).join : value
          text.is_a?(String) ? text.gsub(EMBEDDED, '\1...') : ''
        end

        def head(text, limit)
          [text[0, limit], text.length > limit]
        end

        def tail(text, limit)
          text.length > limit ? [text[-limit, limit], true] : [text, false]
        end

        def language_of(notebook)
          meta = notebook['metadata'].is_a?(Hash) ? notebook['metadata'] : {}
          name = meta['language_info']['name'] if meta['language_info'].is_a?(Hash)
          name ||= meta['kernelspec']['language'] if meta['kernelspec'].is_a?(Hash)
          name[0, 40] if name.is_a?(String)
        end
      end
    end
  end
end
