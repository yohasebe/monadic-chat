# frozen_string_literal: true

require 'set'
require 'time'
require_relative 'desk'
require_relative '../only_tools'
require_relative '../utils/secret_redactor'
require_relative '../utils/privacy/taint'
require_relative '../utils/tool_dispatch_guard'
require_relative '../workspace/chats'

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

      @lock = Mutex.new
      @chats = {}
      @serial = 0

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

      # Whether the app of session's chat has the terminal.
      def available_for_session?(session)
        available?(Monadic::OnlyTools.app_of(session))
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
                'truncated' => truncated, 'request_id' => caller.request_id, 'at' => Time.now.utc.iso8601 }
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
          @serial += 1
          runs = (@chats.delete(chat_id) || [])
          runs << run.merge('id' => @serial)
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

      # What the page is sent for the chat of session: whether its app has
      # the terminal and, when it has, the chat's runs.
      def view(session, chat_id)
        return { 'available' => false } unless available_for_session?(session)

        { 'available' => true, 'runs' => runs(chat_id) }
      end

      # Forgets the runs of chat_id.
      def forget(chat_id)
        @lock.synchronize { @chats.delete(chat_id) }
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
