# frozen_string_literal: false

require_relative "../utils/privacy/marks"
require_relative "../utils/privacy/words"
require_relative "../own_instructions"
require_relative "../common_ground"
require_relative "../workbench/record"
require_relative "../workbench/look/record"
require_relative "../workbench/shown"
require_relative "../library/readings"
require_relative "../workbench/made"
require_relative "../workbench/terminal"
require_relative "../workbench/picture"
require_relative "../workbench/edit_inputs"
require_relative "../workbench/sent"
require_relative "../turn_state/form"
require_relative "../second_opinion"
require_relative "../browser_press"

# Session state management routes
# Export/import conversation state and session data

# Largest saved conversation /load accepts, checked before the body is read (config.ru).
SESSION_LOAD_MAX_BYTES = 500_000_000

# Convert an export (encrypted/masked_only/restored) into the
# standard { parameters, messages } shape that the rest of /load expects.
#
# The header is intentionally compact (only app_name + counts), so we look
# up the app's actual settings via APPS[app_name] to populate model/
# initial_prompt/etc. This keeps export files small while preserving the
# UI invariants that the chat header expects after import.
PRIVACY_SYNTH_APP_KEYS = %w[
  model models temperature max_tokens initial_prompt display_name icon
  group provider reasoning_effort tools description
].freeze

def privacy_synthesize_session(header, body, mode)
  header ||= {}
  app_name = Monadic::Utils::AppNames.current(header["app_name"] || "Chat")
  messages = body["messages"] || []

  # Prefer parameters embedded in the body (newer rich exports preserve the
  # full session state). Fall back to rebuilding from APPS when the body has
  # no parameters (legacy 3-mode privacy exports).
  body_params = body["parameters"]
  parameters = if body_params.is_a?(Hash) && !body_params.empty?
                 body_params.dup
               else
                 base = { "app_name" => app_name }
                 if defined?(APPS) && APPS[app_name]
                   app_settings = APPS[app_name].settings
                   PRIVACY_SYNTH_APP_KEYS.each do |key|
                     value = app_settings[key] || app_settings[key.to_sym]
                     base[key] = value unless value.nil?
                   end
                 end
                 base
               end
  # What the file says of the chat's origin, not what was filled in above.
  said = body_params.is_a?(Hash) ? body_params : {}
  origin = Monadic::ChatOrigin.of_file(body["origin"], { "app_name" => header["app_name"] || "Chat" }.merge(said.compact), messages)
  # The name the file was saved with: /load finds the app it stands for now
  # (Monadic::Utils::AppNames) and what changes with it.
  parameters["app_name"] = body_params.is_a?(Hash) && body_params["app_name"] || header["app_name"] || "Chat"
  parameters["imported_from"] = "privacy_export"
  parameters["imported_mode"] = mode

  result = {
    "parameters" => parameters,
    "messages" => messages,
    "origin" => origin
  }
  result["monadic_state"] = body["monadic_state"] if body["monadic_state"].is_a?(Hash)
  result["progressive_tools"] = body["progressive_tools"] if body["progressive_tools"].is_a?(Hash)
  result["sent_images"] = body["sent_images"] if body["sent_images"].is_a?(Hash)
  result
end


# The chat of the tab a request comes from (tab_id): as its open connection
# holds it, or, while the tab reconnects, as the tab last saved it. A tab
# with neither has no chat (an empty one). The request's own session is
# shared by every tab and is not a chat; it is read only by a request that
# names no tab (older pages).
def tab_chat_session(tab_id)
  return session if tab_id.nil? || tab_id.to_s.empty?

  live = WebSocketHelper.live_session(tab_id)
  return live if live

  saved = WebSocketHelper.fetch_session_state(tab_id.to_s)
  return {} unless saved

  (saved[:chat_state] || {}).merge(messages: saved[:messages], parameters: saved[:parameters],
                                   Monadic::Workspace::Chats::SESSION_KEY => saved[:chat_id])
end

# The marked words of an imported file, checked: a list of { text, type }
# with a known type, as the Privacy container takes them. Raises
# ArgumentError on anything else (the import then stops, rather than go on
# without the words).
def privacy_import_terms(raw)
  return [] if raw.nil?
  raise ArgumentError, "the marked words in the file are not a list" unless raw.is_a?(Array)
  raise ArgumentError, "the file has too many marked words" if raw.size > 200

  require_relative "../utils/privacy/marks"
  known = Monadic::Utils::Privacy::Marks::TYPE_ALIASES.keys
  raw.map do |term|
    text = term.is_a?(Hash) ? term["text"].to_s : ""
    type = term.is_a?(Hash) ? (term["type"] || "PERSON").to_s : ""
    raise ArgumentError, "a marked word in the file is not readable" if text.empty? || text.length > 200 || !known.include?(type)

    { text: text, type: type }
  end.reverse.uniq { |t| t[:text] }.reverse # a word given twice keeps its last type
end

# Get monadic_state for export (Session State mechanism)
get "/monadic_state" do
  content_type :json

  response_data = { success: true, monadic_state: nil }
  session = tab_chat_session(params[:tab_id])

  if session[:monadic_state]
    # Convert symbol keys to strings for JSON serialization
    serializable_state = session[:monadic_state].each_with_object({}) do |(app_key, app_data), result|
      # Skip what files of earlier versions kept beside the app state
      next if %w[conversation_context context_schema].include?(app_key.to_s)

      if app_data.is_a?(Hash)
        result[app_key.to_s] = app_data.each_with_object({}) do |(state_key, state_entry), app_result|
          next unless state_entry.is_a?(Hash) && state_entry.key?(:data)
          app_result[state_key.to_s] = {
            "data" => state_entry[:data],
            "version" => state_entry[:version],
            "updated_at" => state_entry[:updated_at]
          }
        end
      end
    end

    response_data[:monadic_state] = serializable_state
  end

  # Include dynamic-skill unlock state so an exported session restores the
  # skills the model had acquired (reproducibility). Independent of
  # monadic_state — a thin app may have unlocked skills without any state.
  progressive_tools = Monadic::Utils::ProgressiveToolManager.export_unlocked(session)
  response_data[:progressive_tools] = progressive_tools if progressive_tools

  response_data.to_json
end

# Upload a Session JSON file to load past messages. Always returns JSON
# (see JSON routes in docs_dev/developer/anti_pattern_lints.md).
post "/load" do
  content_type :json

  if params[:file]
      begin
        file = params[:file][:tempfile]
        content = file.read
        json_data = JSON.parse(content)

        # Export detection. Three forms:
        #   - encrypted: { schema_version, header, envelope: { kdf, cipher }, integrity }
        #   - masked_only: { header, messages } — no parameters, placeholders intact
        #   - restored: { header, messages, registry } — plain JSON
        # We unwrap each into the standard { parameters, messages } shape so the
        # rest of /load processes them like any other import.
        privacy_terms_source = json_data
        origin = nil
        if json_data.is_a?(Hash) && json_data["envelope"].is_a?(Hash) &&
           json_data["envelope"].dig("cipher", "algorithm") == "AES-256-GCM"
          passphrase = (params[:passphrase] || "").to_s
          if passphrase.empty?
            return { needs_passphrase: true, header: json_data["header"] }.to_json
          end
          require_relative "../utils/privacy/export_cipher"
          begin
            plaintext = Monadic::Utils::Privacy::ExportCipher.decrypt(
              envelope: json_data, passphrase: passphrase
            )
          rescue Monadic::Utils::Privacy::ExportCipher::DecryptionError
            return { needs_passphrase: true, error: "wrong_passphrase" }.to_json
          rescue Monadic::Utils::Privacy::ExportCipher::IntegrityError => e
            return error_json("Privacy file integrity check failed: #{e.message}")
          end
          decrypted = JSON.parse(plaintext)
          privacy_terms_source = decrypted
          json_data = privacy_synthesize_session(json_data["header"], decrypted, "encrypted")
          origin = json_data["origin"]
        elsif json_data.is_a?(Hash) && json_data["header"].is_a?(Hash) &&
              json_data["messages"].is_a?(Array) && !json_data.key?("parameters")
          # Legacy 3-mode privacy export (masked_only or restored plain).
          mode = json_data["registry"].is_a?(Hash) ? "restored" : "masked_only"
          json_data = privacy_synthesize_session(json_data["header"], json_data, mode)
          origin = json_data["origin"]
        end

        # Validate required fields
        unless json_data["parameters"] && json_data["messages"]
          return error_json("Invalid format: missing parameters or messages")
        end

        # The app's prompt instructs the model: it is never one whose text
        # was removed.
        opening = json_data["messages"].first
        if opening.is_a?(Hash) && opening["role"] == "system" && Monadic::Workspace::ErasedText.erased?(opening)
          return error_json("Invalid format: the first message has no text")
        end

        # The conversation is built here and taken over by the tab it was
        # sent from, on its own WebSocket (IMPORT_APPLY): that connection
        # runs the tab's chat, so it stops what is running, starts a new
        # chat and puts this one in. This request's session is not the chat.
        tab_id = params[:tab_id].to_s
        return error_json("Import error: open Monadic Chat in this tab first") if tab_id.empty?

        imported = {}
        require_relative "../utils/privacy/marks"
        marked_in_messages = []
        parse_marks = !(privacy_terms_source.is_a?(Hash) && privacy_terms_source["marks_parsed"] == true)
        # Force initiate_from_assistant and auto_speech to false to prevent unwanted auto-behaviors on import
        # (deletion is not enough because app defaults will override missing keys)
        imported_params = json_data["parameters"].dup
        # A file made with an app that has since been merged into another
        # or removed.
        saved_app = imported_params["app_name"]
        # Settings filled in above from the app there is now tell nothing of it.
        imported[:origin] = origin || Monadic::ChatOrigin.of_file(json_data["origin"], imported_params, json_data["messages"].grep(Hash))
        imported_params["app_name"] = Monadic::Utils::AppNames.merged(saved_app)
        imported_params["initiate_from_assistant"] = false
        imported_params["auto_speech"] = false
        imported[:parameters] = imported_params

        Monadic::Utils::ExtraLogger.log { "[Import] Set parameters: initiate_from_assistant=#{imported_params['initiate_from_assistant']}, auto_speech=#{imported_params['auto_speech']}" }

        # Restore dynamic-skill unlock state so the imported session resumes
        # with the skills the model had acquired (reproducibility). Volatile
        # and absent from older exports, so this is a no-op for those.
        if json_data["progressive_tools"].is_a?(Hash)
          Monadic::Utils::ProgressiveToolManager.import_unlocked(imported, json_data["progressive_tools"])
        end

        # A message whose text was removed holds nothing else of it, whatever
        # the file says.
        erased = Monadic::Workspace::ErasedText
        exchanges = Hash.new { |ids, number| ids[number] = Monadic::Workspace::Ids.generate(:request) }
        json_data["messages"] = json_data["messages"].map do |msg|
          msg.is_a?(Hash) ? erased.clean(msg).merge(msg.slice("exchange")) : msg
        end

        # Check if the first message is a system message
        if json_data["messages"].first && json_data["messages"].first["role"] == "system"
          imported[:parameters]["initial_prompt"] = json_data["messages"].first["text"]
        end

        # The app state the file began with (Monadic::TurnState::Form's
        # base): what fits is kept, what does not is left out and counted.
        # What a file of an earlier version kept here beside the app state
        # (the context of its side panel) is not read.
        state_changes_dropped = 0
        if json_data["monadic_state"].is_a?(Hash)
          legacy = json_data["monadic_state"].transform_keys(&:to_s).transform_values do |entries|
            entries.is_a?(Hash) ? entries.reject { |key, _| key.to_s == "conversation_context" } : entries
          end
          base, state_changes_dropped = Monadic::TurnState::Form.clean_base(legacy)
          imported[:monadic_state] = Monadic::TurnState::Form.to_session(base) if base

          Monadic::Utils::ExtraLogger.log { "[Import] Restored monadic_state for apps: #{Array(base&.keys).join(', ')}" }
        end

        # Process messages.
        # A live speech-to-speech bridge must not survive the canon being
        # replaced: it keeps the upstream socket billing, and its Stop-time
        # merge span would point into the OLD canon and fold the imported
        # history (same invariant as RESET's teardown).
        app_name = imported_params["app_name"]
        imported[:messages] = json_data["messages"].uniq.map do |msg|
          # Skip invalid messages
          next unless msg["role"] && msg["text"]

          text = msg["text"]
          # Words a person marked in what they wrote (⟦…⟧) are read as when
          # typed: taken out and kept for the chat, so they are masked from
          # the start of the imported chat. (A model's reply is not read for
          # marks.)
          # A file this version wrote has its marks taken out already (its
          # brackets are the user's own text), so it is not read again.
          if parse_marks && msg["role"] == "user" && Monadic::Utils::Privacy::Marks.any?(text)
            text, found = Monadic::Utils::Privacy::Marks.extract(text)
            marked_in_messages.concat(found)
          end

          # Create message object with required fields
          mid = msg["mid"] || SecureRandom.hex(4)
          message_obj = {
            "role" => msg["role"],
            "text" => text,
            "html" => text,
            "lang" => detect_language(text),
            "mid" => mid,
            "active" => true
          }
          # A "verify" field saved on an older message is kept as it is.
          message_obj.merge!(msg.slice(*Monadic::Workbench::Terminal::FIELDS))
          message_obj["verify"] = msg["verify"] if msg["verify"].is_a?(Hash)
          message_obj["app_name"] = msg["app_name"].is_a?(String) ? msg["app_name"] : app_name
          # Preserve token count if present in import (for accurate stats without recomputation)
          message_obj["tokens"] = msg["tokens"].to_i if msg.key?("tokens")

          # Add optional fields if present
          message_obj["thinking"] = msg["thinking"] if msg["thinking"]
          message_obj["images"] = msg["images"] if msg["images"]
          # Preserve display metadata (badge sources): interrupted markers
          # and tools_used from speech-to-speech turns (import dropped them,
          # silently losing the badges on round-trip).
          message_obj["interrupted"] = true if msg["interrupted"]
          message_obj["tools_used"] = msg["tools_used"] if msg["tools_used"].is_a?(Array)
          message_obj[erased::FLAG] = true if erased.erased?(msg)
          # Which request a reply answers, by an id of this chat's own.
          if msg["exchange"].is_a?(Integer) && %w[user assistant].include?(msg["role"])
            message_obj[msg["role"] == "user" ? "request_id" : "reply_to"] = exchanges[msg["exchange"]]
          end
          # A user message whose reply was stopped: true only.
          message_obj["reply_stopped"] = true if message_obj["role"] == "user" && msg["reply_stopped"] == true
          edited = Monadic::Workspace::TurnRange.edited_at(msg["edited_at"])
          message_obj["edited_at"] = edited if edited
          spoken = Monadic::Utils::SpokenTrace.clean(msg["spoken"])
          message_obj["spoken"] = spoken if spoken && message_obj["role"] == "user"
          # The user's own instructions it was sent with; what does not fit
          # is left out below.
          own_key = Monadic::OwnInstructions::KEY
          message_obj[own_key] = msg[own_key] if msg.key?(own_key)
          # What the file says the reply made: a record only,
          # which grants nothing here.
          artifacts = Monadic::Workbench::Record.clean(msg["artifacts"])
          message_obj["artifacts"] = artifacts if artifacts
          looks = Monadic::Workbench::Look::Record.clean(msg["workbench_looks"])
          message_obj["workbench_looks"] = looks if looks
          shown = Monadic::Workbench::Shown.clean(msg["workbench_shown"])
          message_obj["workbench_shown"] = shown if shown
          made = Monadic::Workbench::Made.clean(msg["workbench_made"])
          message_obj["workbench_made"] = made if made
          revisions = Monadic::Workbench::Made.clean_revisions(msg["workbench_revisions"])
          message_obj["workbench_revisions"] = revisions if revisions
          # The images of the work screen it went with or sent (their
          # sha256; the file's sent_images holds them).
          pictures = Monadic::Workbench::Picture.clean_all(msg)
          message_obj["workbench_pictures"] = pictures if !pictures.empty? && message_obj["role"] == "user"
          edits = Monadic::Workbench::EditInputs.clean(msg[Monadic::Workbench::EditInputs::KEY])
          message_obj[Monadic::Workbench::EditInputs::KEY] = edits if edits
          readings = Monadic::Library::Readings.clean(msg[Monadic::Library::Readings::KEY])
          message_obj[Monadic::Library::Readings::KEY] = readings if readings
          # The second opinion offered on a reply (shown without its Ask
          # button), and the evaluator's answer.
          offered = Monadic::SecondOpinion.clean_state(msg[Monadic::SecondOpinion::STATE_KEY])
          message_obj[Monadic::SecondOpinion::STATE_KEY] = offered if offered
          opinion = Monadic::SecondOpinion.clean_result(msg[Monadic::SecondOpinion::RESULT_KEY])
          message_obj[Monadic::SecondOpinion::RESULT_KEY] = opinion if opinion
          # The button the AI offered to press on a reply (shown without
          # its chip), and what became of it.
          press = Monadic::BrowserPress.clean_state(msg[Monadic::BrowserPress::STATE_KEY])
          message_obj[Monadic::BrowserPress::STATE_KEY] = press if press
          # What the reply changed in its app's state, taken as the file's
          # data; changes that do not fit are left out, and counted.
          if msg.key?("state_changes")
            changes = Monadic::TurnState::Form.clean_changes(msg["state_changes"])
            if changes
              message_obj["state_changes"] = changes
            else
              state_changes_dropped += 1
            end
          end
          # What the file's chat agreed on, taken in below.
          message_obj.merge!(msg.slice(Monadic::CommonGround::KEY, Monadic::CommonGround::REV))
          message_obj
        end.compact # Remove nil values from invalid messages
        Monadic::Workbench::Made.keep_of_one_chat!(imported[:messages])
        Monadic::CommonGround.import!(imported[:messages])

        begin
          sent_images = Monadic::Workbench::Sent.import_table(json_data["sent_images"], imported[:messages])
        rescue Monadic::Workbench::Sent::BadFile => e
          return error_json("Import error: #{e.message}")
        end
        imported[:sent_images] = sent_images unless sent_images.empty?

        # The words of a file of an earlier version go on being hidden, in the
        # chat's table (a masked file holds none).
        terms_to_restore = begin
          privacy_import_terms(privacy_terms_source.is_a?(Hash) ? privacy_terms_source["terms"] : nil)
        rescue ArgumentError => e
          return error_json("Import error: #{e.message}")
        end
        terms_to_restore = (terms_to_restore + marked_in_messages).reverse.uniq { |t| t[:text] }.reverse
        return error_json("Import error: the file has too many marked words") if terms_to_restore.size > 200
        older_registry = privacy_terms_source.is_a?(Hash) ? privacy_terms_source.fetch("registry", {}) : {}

        # The chat goes on hiding its words with the file's table, under the
        # new chat's own id (the tab takes it with the import).
        word_table = Monadic::Utils::Privacy::Words.file_table(privacy_terms_source, registry: older_registry,
                                                                                    terms: terms_to_restore)
        imported[:word_table] = word_table if word_table
        # A file of a tainted chat (Privacy::Taint) makes a tainted chat,
        # whether it holds the words or not; so does one that hides words.
        if (privacy_terms_source.is_a?(Hash) && privacy_terms_source["tainted"] == true) ||
           Array(word_table && word_table["active"]).any?
          imported[:tainted] = true
        end

        terminal = Monadic::Workbench::Terminal
        if imported[:tainted]
          terminal.strip_messages!(imported[:messages])
        else
          terminal.normalize!(imported[:messages])
        end
        Monadic::Utils::ExtraLogger.log { "JSON import: #{imported[:messages].size} messages read for app '#{app_name}'" }
        token = WebSocketHelper.stage_import(tab_id, imported)

        older_words = older_registry.empty? && terms_to_restore.empty? ? 0 : word_table['active'].size
        { success: true, app_name: app_name, import_token: token, older_words: older_words,
          state_dropped: state_changes_dropped }.to_json
      rescue Monadic::Utils::Privacy::WordTable::Invalid => e
        error_json("Import error: the file's word table could not be read: #{e.message}")
      rescue Monadic::Utils::Privacy::Marks::Invalid => e
        error_json("Import error: words marked with \u27E6 \u27E7 in the file could not be read: #{e.message}")
      rescue JSON::ParserError => e
        error_json("Invalid JSON format")
      rescue => e
        error_json("Import error: #{e.message}")
      end
    else
      error_json("No file selected")
    end
end
