# frozen_string_literal: true

require 'json'
require_relative '../utils/secret_redactor'
require_relative '../utils/spoken_trace'
require_relative '../utils/privacy/words'
require_relative '../workbench/record'
require_relative '../workbench/shown'
require_relative '../workbench/made'
require_relative '../workbench/terminal'
require_relative '../workbench/draw'
require_relative '../workbench/picture'
require_relative '../workbench/selection'
require_relative '../workbench/look/record'
require_relative '../workbench/edit_inputs'
require_relative '../library/readings'
require_relative 'readings'
require_relative '../turn_state/form'
require_relative '../browser_press'
require_relative '../second_opinion'
require_relative '../own_instructions'
require_relative '../chat_origin'
require_relative '../common_ground'
require_relative '../workspace/turn_range'
require_relative '../workspace/erased_text'

module Monadic
  module History
    # What of a chat is written to the history: the fields listed here, and
    # nothing else. A field that is not listed (a newer one, an image's data,
    # the rendered HTML, thinking, a tool's raw record) is left out. What is
    # kept passes through the secret redactor, which removes known keys and
    # 1Password references; the list is the main guard, the redactor a second.
    module Serializer
      FORMAT_VERSION = 1
      MESSAGE_FIELDS = (%w[mid role text app_name lang request_id reply_to timestamp model] + Monadic::Workbench::Terminal::FIELDS).freeze
      ATTACHMENT_FIELDS = %w[attachment_id purpose].freeze
      PARAMETER_FIELDS = %w[
        app_name model reasoning_effort context_size initial_prompt
        websearch math conversation_language temperature max_tokens
        own_instructions
      ].freeze
      HEADING_LIMIT = 80
      SEARCH_TEXT_LIMIT = 200_000

      module_function

      # The payload for a chat, or nil when there is nothing to keep yet
      # (no user message with words or attached files).
      def payload(session)
        params, raw_messages = Monadic::OwnInstructions.kept(value_of(session, :parameters), value_of(session, :messages))
        messages = raw_messages.filter_map { |m| message(m) }
        return nil unless messages.any? { |m| m['role'] == 'user' && (!m['text'].to_s.strip.empty? || m['attachments']) }

        Monadic::Workbench::Terminal.cap!(messages)
        data = {
          'format_version' => FORMAT_VERSION,
          'messages' => messages,
          'parameters' => pick(params, PARAMETER_FIELDS),
          'origin' => Monadic::ChatOrigin.kept(session),
          'monadic_state' => Monadic::TurnState::Form.clean_base(value_of(session, :monadic_state)).first,
          'turn_state_schema' => Monadic::TurnState::Form::SCHEMA,
          'word_table' => Monadic::Utils::Privacy::Words.marked?(session) ? {} : nil
        }.compact
        redacted = Monadic::Utils::SecretRedactor.redact_deep(data)
        # A text redacted now has its words elsewhere: as when it is edited.
        if messages.any? { |m| m.key?(Monadic::CommonGround::KEY) }
          redacted['messages'].zip(messages) do |now, before|
            Monadic::CommonGround.edited!(redacted['messages'], now) unless now['text'] == before['text']
          end
        end
        redacted
      end

      # A one-line heading from the first user message with words in it, and
      # one from the most recent, each cut to HEADING_LIMIT characters.
      def headings(payload)
        texts = payload['messages'].filter_map do |m|
          next if m['role'] != 'user' || Monadic::Workspace::ErasedText.erased?(m)

          line = m['text'].to_s.gsub(/```.*?```/m, ' ').gsub(/\s+/, ' ').strip
          line unless line.empty?
        end
        first = texts.first
        recent = texts.length > 1 ? texts.last : nil
        [cut(first), cut(recent)]
      end

      # The words of the conversation, for finding it again by them.
      def search_text(payload)
        payload['messages'].filter_map do |m|
          m['text'] if %w[user assistant].include?(m['role']) && !Monadic::Workspace::ErasedText.erased?(m)
        end.join("\n")[0, SEARCH_TEXT_LIMIT]
      end

      def message(raw)
        return nil unless raw.is_a?(Hash)

        raw = Monadic::Workspace::ErasedText.clean(raw)
        terminal = Monadic::Workbench::Terminal
        out = terminal.without_runs(pick(raw, MESSAGE_FIELDS)).merge(terminal.fields(raw))
        return nil unless %w[user assistant system].include?(out['role'])

        out[Monadic::Workspace::ErasedText::FLAG] = true if Monadic::Workspace::ErasedText.erased?(raw)
        refs = Array(raw['attachments'] || raw[:attachments]).filter_map do |ref|
          picked = pick(ref, ATTACHMENT_FIELDS)
          picked unless picked.empty?
        end
        out['attachments'] = refs unless refs.empty?
        # A user message whose reply was stopped (StoppedReplies): true only.
        out['reply_stopped'] = true if out['role'] == 'user' && (raw['reply_stopped'] || raw[:reply_stopped]) == true
        # How loud and how long a spoken message was.
        spoken = Monadic::Utils::SpokenTrace.clean(raw['spoken'] || raw[:spoken])
        out['spoken'] = spoken if spoken && out['role'] == 'user'
        # A reply cut short, by Cancel or by speaking over it: true only.
        out['interrupted'] = true if out['role'] == 'assistant' && (raw['interrupted'] || raw[:interrupted]) == true
        edited = Monadic::Workspace::TurnRange.edited_at(raw['edited_at'] || raw[:edited_at])
        out[Monadic::Workspace::TurnRange::EDITED_AT] = edited if edited
        # The user's own instructions it was sent with (the first system
        # message: the ones the chat began with), as payload left them.
        own = Monadic::OwnInstructions.of(raw)
        out[Monadic::OwnInstructions::KEY] = own if own
        artifacts = Monadic::Workbench::Record.clean(raw['artifacts'] || raw[:artifacts])
        out['artifacts'] = artifacts if artifacts
        looks = Monadic::Workbench::Look::Record.clean(raw['workbench_looks'] || raw[:workbench_looks])
        out['workbench_looks'] = looks if looks
        shown = Monadic::Workbench::Shown.clean(raw['workbench_shown'] || raw[:workbench_shown])
        out['workbench_shown'] = shown if shown
        made = Monadic::Workbench::Made.clean(raw['workbench_made'] || raw[:workbench_made])
        out['workbench_made'] = made if made
        # The images of the work screen an image edit sent (their sha256).
        edits = Monadic::Workbench::EditInputs.clean(raw[Monadic::Workbench::EditInputs::KEY] || raw[:workbench_edit_inputs])
        out[Monadic::Workbench::EditInputs::KEY] = edits if edits
        # What a reply read from the Library (Library::Readings).
        readings = Monadic::Library::Readings.clean(raw[Monadic::Library::Readings::KEY] || raw[:library_readings])
        out[Monadic::Library::Readings::KEY] = readings if readings
        # The past chats it read (references only).
        past = Readings.clean(raw[Readings::KEY] || raw[Readings::KEY.to_sym])
        out[Readings::KEY] = past if past
        # The picture of the work screen a user message was sent with (its
        # reference; the picture is in the chat's workbench folder).
        pictures = Monadic::Workbench::Picture.clean_all(raw.transform_keys(&:to_s))
        out['workbench_pictures'] = pictures if !pictures.empty? && out['role'] == 'user'
        # The text a user message was sent with, selected in the work screen.
        selection = Monadic::Workbench::Selection.clean(raw['workbench_selection'] || raw[:workbench_selection])
        out['workbench_selection'] = selection if selection && out['role'] == 'user'
        revisions = Monadic::Workbench::Made.clean_revisions(raw[Monadic::Workbench::Made::REVISIONS_KEY] || raw[:workbench_revisions])
        out[Monadic::Workbench::Made::REVISIONS_KEY] = revisions if revisions
        # What the reply drew on whiteboards (Workbench::Draw).
        drawn = Monadic::Workbench::Draw.clean(raw[Monadic::Workbench::Draw::KEY] || raw[:workbench_drawn])
        out[Monadic::Workbench::Draw::KEY] = drawn if drawn
        # The second opinion offered on a reply and what became of it (no
        # id), and the evaluator's answer (Monadic::SecondOpinion).
        if out['role'] == 'assistant'
          offered = Monadic::SecondOpinion.clean_state(raw[Monadic::SecondOpinion::STATE_KEY] || raw[:second_opinion])
          out[Monadic::SecondOpinion::STATE_KEY] = offered if offered
          opinion = Monadic::SecondOpinion.clean_result(raw[Monadic::SecondOpinion::RESULT_KEY] || raw[:second_opinion_result])
          out[Monadic::SecondOpinion::RESULT_KEY] = opinion if opinion
        end
        # The button the AI offered to press on a reply, and what became of
        # it (Monadic::BrowserPress; no id).
        press = Monadic::BrowserPress.clean_state(raw[Monadic::BrowserPress::STATE_KEY] || raw[:browser_press])
        out[Monadic::BrowserPress::STATE_KEY] = press if press && out['role'] == 'assistant'
        # What the reply changed in its app's state (Monadic::TurnState).
        key = Monadic::TurnState::Form::STATE_CHANGES_KEY
        changes = Monadic::TurnState::Form.clean_changes(raw[key] || raw[key.to_sym])
        out[key] = changes if changes
        # What the chat agreed on by it (Monadic::CommonGround).
        ground = Monadic::CommonGround.clean(raw[Monadic::CommonGround::KEY])
        out[Monadic::CommonGround::KEY] = ground if ground
        rev = raw[Monadic::CommonGround::REV]
        out[Monadic::CommonGround::REV] = rev if Monadic::CommonGround.id?(rev)
        out
      end

      # What is saved for a table with a word to hide that holds a known
      # secret: the history does not say the secret, and a table without the
      # word would no longer hide it, so it reads as no table (the chat, taken
      # back, sends nothing).
      WITHHELD_TABLE = { 'withheld' => true }.freeze

      # A word table as the history keeps it. A word no longer hidden that
      # holds a known secret is left out.
      def saved_words(table)
        values = Monadic::Utils::SecretRedactor.secret_values
        plain = ->(word) { Monadic::Utils::SecretRedactor.redact_values(word, values) == word }
        return WITHHELD_TABLE unless table['active'].all? { |entry| plain.call(entry['word']) }

        table.merge('mapping' => table['mapping'].select { |_, entry| plain.call(entry['word']) },
                    'active' => table['active'].select { |entry| plain.call(entry['word']) },
                    'kept' => table['kept'].select(&plain))
      end

      def pick(hash, fields)
        return {} unless hash.is_a?(Hash)

        fields.each_with_object({}) do |field, out|
          value = hash.key?(field) ? hash[field] : hash[field.to_sym]
          out[field] = value if [String, Integer, Float, TrueClass, FalseClass].any? { |t| value.is_a?(t) }
        end
      end

      def value_of(session, key)
        session[key] || session[key.to_s]
      end

      def cut(text)
        return nil if text.nil?

        text.length > HEADING_LIMIT ? "#{text[0, HEADING_LIMIT - 1]}…" : text
      end
    end
  end
end
