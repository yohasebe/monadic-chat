# frozen_string_literal: true

require 'securerandom'
require 'set'
require 'time'
require_relative 'area'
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
    # The runs are kept by chat in this process, at most ENTRIES and
    # CHAT_CHARS characters a chat and CHATS chats, and are not saved with
    # the chat or exported. Text is shown as plain text: escape sequences
    # and other controls are taken out, a carriage return starts a line, and
    # known secrets are replaced. A chat that hides words keeps none, and
    # loses what it kept.
    #
    # A run's id is random (ID), never one of an earlier process, so that a
    # mark the page holds names that run or none. The page is sent a run's
    # parts as lines, split here only (lines_of): the code (of run_code) and
    # the output; the user marks lines by these numbers.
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
      # Escape sequences (CSI, OSC and other two-character ones) and the
      # controls left after them, except newline and tab.
      ESCAPES = /\e\[[0-?]*[ -\/]*[@-~]|\e\][^\a\e]*(?:\a|\e\\)?|\e[@-Z\\-_]/
      CONTROLS = /[\p{Cc}&&[^\n\t]]|\p{Cf}/
      ID = /\Atr_\h{24}\z/
      # The parts of a run the user can mark: the code (of run_code only)
      # and the output.
      PARTS = %w[code output].freeze

      @lock = Mutex.new
      @chats = {}
      # Whether a session is a live one (a model that speaks): set by the
      # WebSocket layer, which decides it.
      @live = ->(_session) { false }
      # The tab of the work screen each tab's page has in front, by chat:
      # { chat_id => { tab => [generation, area] } }, for a chat with no
      # board (which keeps it otherwise), at most CHATS chats.
      @shown = {}

      class << self
        attr_accessor :live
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
      def record(caller, tool:, input:, folder:, output:, command: nil)
        chat_id = caller&.chat_id
        return false unless chat_id && RECORDED_TOOLS.include?(tool.to_s)
        return false unless Monadic::Utils::Privacy::Taint.allows?(chat_id, :work_screen)

        text, truncated = clip(clean(output), OUTPUT_CHARS, OUTPUT_LINES)
        given = clean(input)
        run = { 'tool' => tool.to_s, 'command' => clean(command)[0, 200], 'input' => given[0, INPUT_CHARS],
                'input_truncated' => given.length > INPUT_CHARS, 'folder' => folder.to_s, 'output' => text,
                'truncated' => truncated, 'request_id' => caller.request_id, 'at' => Time.now.utc.iso8601,
                'asker' => asker_of(caller) }.compact
        kept = Monadic::Workspace::Chats.admit_in_epoch(chat_id, caller.epoch) do
          next false unless Monadic::Utils::Privacy::Taint.allows?(chat_id, :work_screen)

          keep(chat_id, run)
          true
        end
        Channel.changed(chat_id) if kept && defined?(Channel)
        kept == true
      rescue StandardError => e
        Monadic::Utils::ExtraLogger.log { "[Workbench] Terminal run not kept: #{e.class}" } if defined?(Monadic::Utils::ExtraLogger)
        false
      end

      def keep(chat_id, run)
        @lock.synchronize do
          runs = (@chats.delete(chat_id) || [])
          runs << run.merge('id' => "tr_#{SecureRandom.hex(12)}")
          runs.shift while runs.size > ENTRIES
          runs.shift while runs.size > 1 && runs.sum { |kept| kept['input'].length + kept['output'].length } > CHAT_CHARS
          @chats[chat_id] = runs
          @chats.shift while @chats.size > CHATS
        end
      end

      # The runs kept for chat_id, oldest first (copies). None for a chat
      # that hides words: what it kept before it began to is forgotten.
      def runs(chat_id)
        return [] unless chat_id

        unless Monadic::Utils::Privacy::Taint.allows?(chat_id, :work_screen)
          forget(chat_id)
          return []
        end

        @lock.synchronize { Array(@chats[chat_id]).map(&:dup) }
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
      # The page of tab (of generation) is told which runs it asked for.
      def view(session, chat_id, tab: nil, generation: nil)
        return { 'available' => false } unless available_for_session?(session)

        { 'available' => true, 'runs' => runs(chat_id).map { |kept| shown(kept, tab: tab, generation: generation) } }
      end

      # A run as the page is sent it: what ran is a heading for a command,
      # and lines for code. asked: the page of tab (of generation) asked for
      # it (and, in a voice turn, since: the tab in front as the user began
      # to speak).
      def shown(run, tab: nil, generation: nil)
        code = run['tool'] == 'run_code'
        asker = run['asker']
        asked = !!(asker && tab && asker['tab'] == tab.to_s && asker['generation'] == generation)
        run.slice('id', 'tool', 'command', 'folder', 'input_truncated', 'truncated', 'at')
           .merge('input' => code ? nil : run['input'], 'code_lines' => code ? lines_of(run, 'code') : nil,
                  'output_lines' => lines_of(run, 'output'), 'asked' => asked || nil,
                  'voice' => (asked && asker['voice']) || nil, 'since' => asked ? asker['since'] : nil).compact
      end

      # Forgets the runs of chat_id, and the tabs it had in front.
      def forget(chat_id)
        @lock.synchronize do
          @shown.delete(chat_id)
          @chats.delete(chat_id)
        end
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
