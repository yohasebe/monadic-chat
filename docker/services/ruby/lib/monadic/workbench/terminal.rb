# frozen_string_literal: true

require 'securerandom'
require 'set'
require 'time'
require_relative 'area'
require_relative '../adapters/bash_command_helper'
require_relative 'desk'
require_relative '../only_tools'
require_relative '../utils/secret_redactor'
require_relative '../utils/privacy/taint'
require_relative '../utils/tool_dispatch_guard'
require_relative '../workspace/chats'
require_relative '../workspace/shared_folder_preview'

module Monadic
  module Workbench
    # The terminal tab of the work screen: each run of a tool that runs code
    # or a command (RUN_TOOLS) in a chat, as the user reads it. The user
    # cannot type in it; the runs are the AI's, and what they returned has
    # already gone to the model as the tool's result.
    #
    # An app has the terminal when its desk allows it (Desk `terminal`) and
    # it offers one of RUN_TOOLS (always or conditional); the page shows the
    # tab only then.
    #
    # Reply messages keep the chat's latest runs, up to ENTRIES runs and
    # CHAT_CHARS characters of input and output together. An unmasked
    # export includes them when chosen. A request that ends without a
    # reply message loses its runs but can keep an installation attempt on
    # the user's message. The cache holds up to CHATS chats.
    #
    # The tab shows the runs of the newest reply that ran something
    # (newest_reply); those of earlier replies stay kept, and are read from
    # their turn's card (past).
    #
    # The page shows plain text. Escape sequences and other controls are
    # taken out, a carriage return starts a line and known secrets are
    # replaced. A chat that hides words keeps no runs and loses what it kept.
    #
    # A run's id is random (ID), never one of an earlier process, so that a
    # mark the page holds names that run or none. The page is sent a run's
    # parts as lines, split here only (lines_of): the code (of run_code) or
    # the command (of the others), and the output; the user marks lines by these numbers.
    module Terminal
      RUN_TOOLS = %w[run_code run_bash_command].freeze
      # The runs shown: RUN_TOOLS and installing a library (which changes
      # the environment every chat runs in).
      RECORDED_TOOLS = (RUN_TOOLS + %w[lib_installer]).freeze
      ENTRIES = 50
      CHAT_CHARS = 120_000
      CHATS = 50
      INPUT_CHARS = 16_000
      OUTPUT_CHARS = 32_000
      OUTPUT_LINES = 400
      FOLDER_CHARS = 512
      # The runs kept on a reply, oldest first.
      RUNS = 'workbench_runs'
      # How many of the reply's runs fell outside the chat's limits.
      OMITTED = 'workbench_runs_omitted'
      # Whether the reply tried to install a library, whatever the outcome.
      INSTALLED = 'workbench_installed'
      FIELDS = [RUNS, OMITTED, INSTALLED].freeze
      KEYS = (FIELDS + FIELDS.map(&:to_sym)).freeze
      # Escape sequences (CSI, OSC and other two-character ones) and the
      # controls left after them, except newline and tab.
      ESCAPES = /\e\[[0-?]*[ -\/]*[@-~]|\e\][^\a\e]*(?:\a|\e\\)?|\e[@-Z\\-_]/
      CONTROLS = /[\p{Cc}&&[^\n\t]]|\p{Cf}/
      ID = /\Atr_\h{24}\z/
      # The parts of a run the user can mark: the code (of run_code only)
      # and the output.
      PARTS = %w[code command output].freeze

      @lock = Mutex.new
      @chats = {}
      # Runs awaiting a reply, by chat, epoch and request, with the count
      # omitted and any install attempt. These stay outside the cache.
      @pending = {}
      # Recent requests that ended, with [chat, epoch, mid] for those
      # whose reply can still receive a tool's output, true for the rest.
      @closed = {}
      # The last run number given out or restored in each chat.
      @sequence = Hash.new(0)
      Monadic::Workspace::Chats.on_change do |event, session|
        forget(session[Monadic::Workspace::Chats::SESSION_KEY]) if event == :replaced
      end
      # Whether a session is a live one (a model that speaks): set by the
      # WebSocket layer, which decides it.
      @live = ->(_session) { false }
      # The tab of the work screen each tab's page has in front, by chat:
      # { chat_id => { tab => [generation, area] } }, for a chat with no
      # board (which keeps it otherwise), at most CHATS chats.
      @shown = {}

      class << self
        attr_accessor :live, :on_late_run
      end

      module_function

      # Whether the app named app_name (an APPS key) has the terminal.
      def available?(app_name)
        return false unless Desk.for_app(app_name)[:terminal]

        settings = Monadic::OnlyTools.settings_of(app_name) or return false
        names = Monadic::Utils::ToolDispatchGuard.offered_names(settings[:tools] || settings['tools'])
        only = Monadic::OnlyTools.named(app_name)
        names &= Set.new(only) if only
        RUN_TOOLS.any? { |name| names.include?(name) }
      end

      # Whether the app of session's chat has the terminal: a live session
      # (a model that speaks) runs code with its own run_code, where the
      # app's desk allows the terminal.
      def available_for_session?(session)
        app_name = Monadic::OnlyTools.app_of(session)
        return Desk.for_app(app_name)[:terminal] == true if live?(session)

        available?(app_name)
      end

      def live?(session)
        Terminal.live.call(session) == true
      rescue StandardError
        false
      end

      # Keeps the tab (area, one of Area::TABS) tab's page (of generation)
      # has in front in chat_id.
      def shown!(chat_id, tab:, generation:, area:)
        return unless chat_id && tab && !generation.nil?

        @lock.synchronize do
          tabs = (@shown.delete(chat_id) || {})
          tabs[tab.to_s] = [generation, area.to_s]
          @shown[chat_id] = tabs
          @shown.shift while @shown.size > CHATS
        end
      end

      # The tab tab's page of generation has in front in chat_id, or nil.
      def shown_area(chat_id, tab:, generation:)
        kept = @lock.synchronize { @shown.dig(chat_id, tab.to_s) }
        kept && kept[0] == generation ? kept[1] : nil
      end

      # Keeps a run for the chat of caller (a Caller) and tells the chat's
      # tabs: tool (one of RECORDED_TOOLS), what ran (input) and with what
      # (command, for code), the folder it ran in (relative to the shared
      # folder; empty for an install) and what it printed. Kept only while
      # the chat is still in the epoch caller began in and does not hide
      # words. Never raises.
      def record(caller, tool:, input:, folder:, output:, command: nil, packager: nil)
        chat_id = caller&.chat_id
        return false unless chat_id && RECORDED_TOOLS.include?(tool.to_s)
        return false unless Monadic::Utils::Privacy::Taint.allows?(chat_id, :work_screen)

        run = clean_runs([{ 'tool' => tool.to_s, 'input' => input.to_s, 'output' => output.to_s,
                            'packager' => packager, 'folder' => folder.to_s, 'command' => command.to_s, 'at' => Time.now.utc.iso8601 }]).first
        kept = pending(caller, late: true) do |entry|
          @sequence[chat_id] += 1
          run.merge!('seq' => @sequence[chat_id], 'id' => new_id, 'request_id' => caller.request_id,
                     'asker' => asker_of(caller))
          entry[RUNS] << run.compact
          cap!([entry]) { |seq| entry[:through] = [entry[:through].to_i, seq].max }
        end
        Channel.changed(chat_id) if kept && defined?(Channel)
        Terminal.on_late_run&.call(caller) if kept == :appended
        !!kept
      rescue StandardError => e
        Monadic::Utils::ExtraLogger.log { "[Workbench] Terminal run not kept: #{e.class}" } if defined?(Monadic::Utils::ExtraLogger)
        false
      end

      # A fresh id for a run the page can mark.
      def new_id
        "tr_#{SecureRandom.hex(12)}"
      end

      # Yields the request's entry while its chat still keeps runs. True
      # for an open request, :appended for a run added to an existing card.
      def pending(caller, late: false)
        chat_id = caller&.chat_id
        return false unless chat_id && caller.request_id

        Monadic::Workspace::Chats.admit_in_epoch(chat_id, caller.epoch) do
          @lock.synchronize do
            next false unless Monadic::Utils::Privacy::Taint.allows?(chat_id, :work_screen)

            target = @closed[caller.request_id]
            unless target
              key = [chat_id, caller.epoch, caller.request_id]
              yield(@pending[key] ||= { RUNS => [] })
              next true
            end

            next false unless late && target.is_a?(Array) && target.first(2) == [chat_id, caller.epoch]

            session = caller.session
            next false unless session && session[Monadic::Workspace::Chats::SESSION_KEY] == chat_id
            next false unless Monadic::Utils::Privacy::Taint.allows?(session, :work_screen)

            message = Array(session[:messages]).find { |msg| msg['mid'] == target.last && msg['role'] == 'assistant' }
            next false if message.nil? || Monadic::Workspace::ErasedText.erased?(message)

            entry = { RUNS => [] }
            yield entry
            attach(session, message, entry)
            :appended
          end
        end
      end

      # Records the install attempt on caller's request.
      def installing(caller)
        pending(caller) { |entry| entry[INSTALLED] = true }
      end

      # Drops any runs the request ended without a reply for and tells
      # the tabs of each chat that lost runs. Only unsealed installation
      # attempts are passed back to the caller, outside the lock.
      def close(request_id)
        return unless request_id

        attempts = []
        removed = @lock.synchronize do
          finish(request_id)
          @pending.keys.select { |key| key.last == request_id }.each do |key|
            attempts << key if @pending.delete(key)[INSTALLED]
          end
        end
        attempts.each { |chat, epoch,| yield chat, epoch } if block_given?
        removed.each { |chat_id,| Channel.changed(chat_id) if defined?(Channel) }
      end

      # Remembers the first outcome of request_id. Called with the lock held.
      def finish(request_id, target = true)
        @closed[request_id] ||= target
        @closed.shift while @closed.size > 4096
      end

      # The messages sent to the page without their terminal fields.
      def page(messages)
        messages.map { |message| without_runs(message) }
      end

      # The runs in list with just the fields a reply keeps, their text
      # cleaned and cut to the limits of each part. Skips invalid runs.
      def clean_runs(list)
        return [] unless list.is_a?(Array)

        list.filter_map do |raw|
          next unless raw.is_a?(Hash) && RECORDED_TOOLS.include?(raw['tool'])
          next unless %w[input output].all? { |key| raw[key].is_a?(String) }
          next unless %w[command folder].all? { |key| raw.fetch(key, '').is_a?(String) }

          input = clean(raw['input'])
          output, cut = clip(clean(raw['output']), OUTPUT_CHARS, OUTPUT_LINES)
          run = { 'tool' => raw['tool'], 'input' => input[0, INPUT_CHARS], 'output' => output,
                  'command' => clean(raw['command'])[0, 200], 'folder' => clean(raw['folder'])[0, FOLDER_CHARS],
                  'input_truncated' => raw['input_truncated'] == true || input.length > INPUT_CHARS,
                  'truncated' => raw['truncated'] == true || cut }
          if raw['tool'] == 'lib_installer' && MonadicHelper::INSTALLERS.key?(raw['packager'])
            run['packager'] = raw['packager']
          end
          seq = raw['seq']
          run['seq'] = seq if seq.is_a?(Integer) && seq.positive?
          at = raw['at']
          if at.is_a?(String) && at.bytesize <= 40
            begin
              run['at'] = Time.iso8601(at).utc.iso8601
            rescue ArgumentError
              # An invalid date does not invalidate the output.
            end
          end
          run
        end
      end

      # The message without its terminal fields, leaving the original alone.
      def without_runs(message)
        return message unless message.is_a?(Hash) && KEYS.any? { |key| message.key?(key) }

        message.except(*KEYS)
      end

      # Removes the terminal fields from every message in place.
      def strip_messages!(messages)
        messages.each do |msg|
          KEYS.each { |key| msg.delete(key) } if msg.is_a?(Hash)
        end
      end

      def installed?(message)
        role = message['role'] || message[:role]
        (role == 'assistant' || role == 'user') && message.fetch(INSTALLED, message[INSTALLED.to_sym]) == true
      end

      # A prompt can keep an attempt, but only a reply can carry runs.
      def fields(message)
        result = {}
        result[INSTALLED] = true if installed?(message)
        return result unless (message['role'] || message[:role]) == 'assistant'

        runs = clean_runs(message[RUNS] || message[RUNS.to_sym])
        omitted = message.fetch(OMITTED, message[OMITTED.to_sym])
        result[RUNS] = runs unless runs.empty?
        result[OMITTED] = omitted if omitted.is_a?(Integer) && omitted.positive?
        result
      end

      # Messages may finish in a different order from their tools. Keep
      # the newest suffix in record order, charging each drop to its reply.
      # A pending request may already have dropped a large run. Even if
      # an older, shorter run would now fit, it is outside that suffix.
      def cap!(messages, through: 0)
        pairs = messages.flat_map do |msg|
          msg.is_a?(Hash) ? Array(msg[RUNS]).map { |run| [run, msg] } : []
        end
        pairs.sort_by! { |run,| run.fetch('seq', 0) }
        chars = 0
        dropped = pairs.size
        pairs.reverse_each.take(ENTRIES).each do |run, _|
          chars += run['input'].length + run['output'].length
          break if chars > CHAT_CHARS || run.fetch('seq', 1) <= through

          dropped -= 1
        end
        yield pairs[dropped - 1].first['seq'] if dropped.positive? && block_given?
        counts = Hash.new(0).compare_by_identity
        pairs.first(dropped).each { |_, msg| counts[msg] += 1 }
        counts.each do |msg, count|
          msg[OMITTED] = msg.fetch(OMITTED, 0) + count
          msg[RUNS].shift(count)
          msg.delete(RUNS) if msg[RUNS].empty?
        end
        pairs.drop(dropped).map(&:first)
      end

      # Checks the loaded messages in place, gives them distinct ids and
      # puts their runs in record order within the chat's limits.
      def normalize!(messages)
        ids = Set.new
        entries = []
        messages.each do |msg|
          next unless msg.is_a?(Hash)

          mid = msg['mid']
          if msg.key?('mid') && !(mid.is_a?(String) && mid.length.between?(1, 64) && ids.add?(mid))
            msg['mid'] = SecureRandom.hex(12)
            ids.add(msg['mid'])
          end
          data = fields(msg)
          strip_messages!([msg])
          msg.merge!(data)
          entries.concat(Array(msg[RUNS]))
        end
        # Files without sequence numbers use message order. Break ties
        # in file order and give each entry its own sequence.
        unless entries.all? { |run| run['seq'] } && entries.map { |run| run['seq'] }.uniq.size == entries.size
          entries.each_with_index.sort_by { |run, i| [run.fetch('seq', i + 1), i] }
                 .each_with_index { |(run, _), i| run['seq'] = i + 1 }
        end
        messages.each { |msg| msg[RUNS].sort_by! { |run| run['seq'] } if msg.is_a?(Hash) && msg[RUNS] }
        cap!(messages)
      end

      # Adds a fragment's runs, omitted count and install attempt to the
      # reply it joins.
      def fold!(into, from)
        into[RUNS] = (Array(into[RUNS]) + from[RUNS]).sort_by { |run| run['seq'] } if from[RUNS]
        into[OMITTED] = into.fetch(OMITTED, 0) + from[OMITTED] if from[OMITTED]
        into[INSTALLED] = true if from[INSTALLED]
      end

      # A later result of a folded Live card goes to the card that kept it.
      def fold_reply!(session, into, from)
        chat_id = session[Monadic::Workspace::Chats::SESSION_KEY]
        @lock.synchronize do
          fold!(into, from)
          @closed.each_value do |target|
            target[2] = into['mid'] if target.is_a?(Array) && target.first == chat_id && target.last == from['mid']
          end
        end
      end

      # Adds a request's runs to its card and updates the cache under the lock.
      def attach(session, message, entry)
        fold!(message, fields(entry.merge('role' => 'assistant')))
        cache(session[Monadic::Workspace::Chats::SESSION_KEY], session[:messages], entry[RUNS], through: entry[:through].to_i)
      end

      # Moves the request's runs to its reply once and updates the chat's
      # cache, keeping the ids of the runs still shown.
      def seal(session, request_id, message)
        chat_id = session[Monadic::Workspace::Chats::SESSION_KEY]
        return unless chat_id && request_id && session[:messages] && message['role'] == 'assistant'

        epoch = Monadic::Workspace::Chats.epoch(chat_id)
        Monadic::Workspace::Chats.admit_in_epoch(chat_id, epoch) do
          @lock.synchronize do
            entry = @pending.delete([chat_id, epoch, request_id])
            unless message['mid'] && Monadic::Utils::Privacy::Taint.allows?(session, :work_screen)
              finish(request_id)
              next
            end

            finish(request_id, [chat_id, epoch, message['mid']])
            attach(session, message, entry) if entry
          end
        end
      end

      # Builds the cache from the replies within the chat's limits. A fresh
      # view gives the runs new ids. Called with the lock held.
      def cache(chat_id, messages, live = [], fresh: false, through: 0)
        previous = fresh ? [] : Array(@chats[chat_id])
        by_seq = (previous + live).to_h { |run| [run['seq'], run] }
        cap!(messages, through: through) { |seq| through = [through, seq].max }
        if through.positive?
          @pending.each do |(chat, _, _), entry|
            entry[:through] = [entry[:through].to_i, through].max if chat == chat_id
          end
        end
        runs = messages.flat_map do |msg|
          Array(msg[RUNS]).map do |run|
            old = by_seq[run['seq']]
            run.merge('mid' => msg['mid'], 'id' => old ? old['id'] : new_id, 'asker' => old&.dig('asker')).compact
          end
        end
        @sequence[chat_id] = [@sequence[chat_id], runs.map { |run| run['seq'] }.max.to_i].max
        @chats.delete(chat_id)
        @chats[chat_id] = runs.sort_by { |run| run['seq'] }
        @chats.shift while @chats.size > CHATS
      end

      # Restores the terminal from the chat's messages, keeping open
      # requests of the same epoch. A chat that hides words loses both.
      def replace_from_messages!(session, fresh: true, removed: nil, edited: nil)
        chat_id = session[Monadic::Workspace::Chats::SESSION_KEY]
        messages = session[:messages] || []
        return unless chat_id

        epoch = Monadic::Workspace::Chats.epoch(chat_id)
        Monadic::Workspace::Chats.admit_in_epoch(chat_id, epoch) do
          @lock.synchronize do
            @pending.delete_if { |(chat, generation, _), _| chat == chat_id && generation != epoch }
            unless Monadic::Utils::Privacy::Taint.allows?(session, :work_screen)
              strip_messages!(messages)
              discard(chat_id)
              next
            end

            normalize!(messages) if fresh
            if removed || edited
              cards = edited ? [edited] : (removed.is_a?(Array) ? removed : [removed])
              attempted = edited && installed?(edited)
              targets = cards.to_h { |card| [[chat_id, epoch, card['mid']], true] }
              strip_messages!(cards)
              edited[INSTALLED] = true if attempted
              @closed.transform_values! { |target| targets.key?(target) ? true : target }
            end
            cache(chat_id, messages, fresh: fresh)
          end
        end
      end

      # Updates the cache after a change to the replies and tells the tabs.
      def changed!(session, removed: nil, edited: nil)
        replace_from_messages!(session, fresh: false, removed: removed, edited: edited)
        chat_id = session[Monadic::Workspace::Chats::SESSION_KEY]
        Channel.changed(chat_id) if chat_id && defined?(Channel)
      end

      # Copies of the chat's runs, including those still awaiting a reply,
      # in record order within the chat's limits.
      def runs(chat_id)
        return [] unless chat_id
        unless Monadic::Utils::Privacy::Taint.allows?(chat_id, :work_screen)
          forget(chat_id)
          return []
        end

        epoch = Monadic::Workspace::Chats.epoch(chat_id)
        @lock.synchronize do
          all = Array(@chats[chat_id]).dup
          through = 0
          @pending.each do |(chat, generation, _), entry|
            next unless chat == chat_id && generation == epoch

            through = [through, entry[:through].to_i].max
            all.concat(entry[RUNS])
          end
          cap!([{ RUNS => all.sort_by { |run| run['seq'] } }], through: through).map(&:dup)
        end
      end

      # The run id of chat_id (a copy), or nil.
      def run(chat_id, id)
        return nil unless id.is_a?(String) && id.match?(ID)

        runs(chat_id).find { |kept| kept['id'] == id }
      end

      # The lines of part (PARTS) of run, numbered from 1 by their place, or
      # nil when the run has no such part.
      def lines_of(run, part)
        text = case part
               when 'code' then run['tool'] == 'run_code' ? run['input'] : nil
               when 'command' then run['tool'] == 'run_code' ? nil : run['input']
               when 'output' then run['output']
               end
        text && Monadic::Workspace::SharedFolderPreview.text_lines(text)
      end

      # The connection a run was asked from (caller's tab and generation),
      # kept with the run and never sent: the page of that connection alone
      # is told the run was asked there (shown). A voice turn keeps the tab
      # the user had in front as they began to speak (since).
      def asker_of(caller)
        return nil unless caller.respond_to?(:tab) && caller.tab && !caller.generation.nil?

        voice = caller.voice == true
        { 'tab' => caller.tab.to_s, 'generation' => caller.generation, 'voice' => voice,
          'since' => voice && Area::TABS.include?(caller.attention) ? caller.attention : nil }
      end

      # What the page is sent for the chat of session: whether its app has
      # the terminal and, when it has, the chat's runs, their parts as lines.
      # The page of tab (of generation) is told which runs it asked for, and
      # which are an earlier reply's (earlier: kept, not shown). mid: the
      # reply that keeps the run.
      def view(session, chat_id, tab: nil, generation: nil)
        return { 'available' => false } unless available_for_session?(session)

        unless Monadic::Utils::Privacy::Taint.allows?(session, :work_screen)
          forget(chat_id)
          return { 'available' => true, 'runs' => [] }
        end

        if session[:messages] && !@lock.synchronize { @chats.key?(chat_id) }
          replace_from_messages!(session, fresh: false)
        end
        kept = runs(chat_id)
        newest = newest_reply(kept, session[:messages])
        { 'available' => true, 'runs' => kept.map do |run|
          out = shown(run, tab: tab, generation: generation)
          out['mid'] = run['mid'] if run['mid']
          reply_of(run) == newest ? out : out.merge('earlier' => true)
        end }
      end

      # The reply whose runs the tab shows (reply_of): the request that ran
      # something and has no message yet, the one that began to last, or the
      # last of messages with runs. A run added to an earlier card changes
      # neither.
      def newest_reply(kept, messages)
        open = kept.reject { |run| run['mid'] }
        return open.uniq { |run| run['request_id'] }.last['request_id'] if open.any?

        mids = kept.to_set { |run| run['mid'] }
        Array(messages).reverse_each { |msg| return msg['mid'] if mids.include?(msg['mid']) }
        reply_of(kept.last)
      end

      # The reply run is of: its message, or its request before it has one.
      def reply_of(run)
        run && (run['mid'] || run['request_id'])
      end

      # The terminal as the message mid left it, for reading only: the runs
      # and omitted count of the newest reply up to it that ran something.
      # Nil for an unknown message or a chat without a visible log.
      def past(session, mid)
        return unless available_for_session?(session) && Monadic::Utils::Privacy::Taint.allows?(session, :work_screen)

        messages = Array(session[:messages])
        index = messages.index { |msg| msg['mid'] == mid }
        return unless index

        reply = messages.take(index + 1).reverse.find { |msg| msg[RUNS] || msg[OMITTED] } || {}
        { 'runs' => Array(reply[RUNS]).map { |run| shown(run) }, 'omitted' => reply.fetch(OMITTED, 0) }
      end

      # A run as the page is sent it, each part as its lines. asked: the page of tab (of generation) asked for
      # it (and, in a voice turn, since: the tab in front as the user began
      # to speak).
      def shown(run, tab: nil, generation: nil)
        asker = run['asker']
        asked = !!(asker && tab && asker['tab'] == tab.to_s && asker['generation'] == generation)
        run.slice('id', 'tool', 'packager', 'command', 'folder', 'input_truncated', 'truncated', 'at')
           .merge('code_lines' => lines_of(run, 'code'), 'command_lines' => lines_of(run, 'command'),
                  'output_lines' => lines_of(run, 'output'), 'asked' => asked || nil,
                  'voice' => (asked && asker['voice']) || nil, 'since' => asked ? asker['since'] : nil).compact
      end

      # Forgets the runs of chat_id, and the tabs it had in front.
      def forget(chat_id)
        @lock.synchronize do
          @shown.delete(chat_id)
          discard(chat_id)
        end
      end

      # Drops the chat's cached and pending runs and its last run number.
      # Called with the lock held.
      def discard(chat_id)
        @chats.delete(chat_id)
        @sequence.delete(chat_id)
        @closed.transform_values! { |target| target.is_a?(Array) && target.first == chat_id ? true : target }
        @pending.delete_if { |(chat, _, _), _| chat == chat_id }
      end

      def clean(text)
        s = text.to_s.dup
        s = s.force_encoding(Encoding::UTF_8) unless s.encoding == Encoding::UTF_8
        s = s.scrub('?')
        Monadic::Utils::SecretRedactor.redact(s.gsub(ESCAPES, '').gsub(/\r\n?/, "\n").gsub(CONTROLS, ''))
      end

      # text cut to at most chars characters and lines lines, and whether it
      # was cut.
      def clip(text, chars, lines)
        cut = text.lines.first(lines).join
        cut = cut[0, chars]
        [cut, cut.length < text.length]
      end
    end
  end
end
