# frozen_string_literal: true

require 'base64'
require 'json'
require 'time'
require_relative '../privacy/export_cipher'

# WebSocket handlers for exporting a conversation.
#
# Export uses two orthogonal axes:
#   - encrypt:  true (AES-256-GCM + Argon2id) | false (plain JSON)
#   - content:  "restored" (default)          | "masked" (placeholders only)
#
# `encrypt` is always available: it protects the file at rest, while a
# chat's word table hides words in what is sent. The two are independent.

require_relative '../privacy/outbound'
require_relative '../privacy/taint'
require_relative '../../second_opinion'
require_relative '../../own_instructions'
require_relative '../../browser_press'
require_relative '../../workbench/record'
require_relative '../../workbench/shown'
require_relative '../../workbench/made'
require_relative '../../workbench/terminal'
require_relative '../../workbench/look/record'
require_relative '../../workbench/picture'
require_relative '../../workbench/edit_inputs'
require_relative '../../library/readings'
require_relative '../../workbench/sent'
require_relative '../../turn_state/form'
require_relative '../progressive_tool_manager'

module WebSocketHelper
  PRIVACY_EXPORT_MODES = %w[encrypted masked_only restored].freeze
  PRIVACY_EXPORT_CONTENT = %w[restored masked].freeze

  PAGE_OUT_OF_DATE = 'This page is out of date. Reload the page to go on.'

  # What only a page loaded before this version sends. It is answered here,
  # as a command the page must not repeat, so that it is never taken for a
  # message to the model. The page's switch goes back to off with the reply.
  private def handle_ws_page_out_of_date(connection)
    send_to_client(connection, { "type" => "privacy_toggle_ack", "enabled" => false, "error" => nil })
    send_to_client(connection, { "type" => "error", "content" => PAGE_OUT_OF_DATE })
  end

  private def privacy_container_coming_up?
    deps = Monadic::Utils::ContainerDependencies
    deps.starting?(:privacy) || deps.container_running?(:privacy)
  rescue StandardError
    false
  end

  # The legacy `mode` parameter ("encrypted"|"masked_only"|"restored") is
  # accepted for backward compatibility and translated to the new axes.
  # Sends "privacy_export_data" with base64-encoded JSON content for the
  # download trigger on the client.
  private def handle_ws_privacy_export(connection, session, obj)
    encrypt, content_kind = privacy_export_params(obj)
    unless PRIVACY_EXPORT_CONTENT.include?(content_kind)
      send_to_client(connection, {
        "type" => "privacy_export_error",
        "request_id" => export_request_id(obj),
        "error" => "invalid_content",
        "valid_content" => PRIVACY_EXPORT_CONTENT
      })
      return
    end

    word_table = Monadic::Utils::Privacy::Words.table(session)
    # Both kinds of file say the chat is tainted, so that it is again once
    # imported (Privacy::Taint).
    tainted = Monadic::Utils::Privacy::Taint.tainted?(session)
    include_runs = content_kind == "restored" && obj.fetch("include_terminal", true) == true &&
                   Monadic::Utils::Privacy::Taint.allows?(session, :work_screen)
    messages = privacy_clean_messages(session[:messages] || [], include_runs: include_runs)
    Monadic::Workbench::Terminal.cap!(messages) if include_runs

    parameters = privacy_export_parameters(session)
    parameters, messages = Monadic::OwnInstructions.kept(parameters, messages)

    # A masked file is masked by the chat's active words and holds no table;
    # only a restored file carries the table, so a shared one cannot be
    # turned back.
    remask = word_table ? Monadic::Utils::Privacy::Words.masking(word_table) : {}
    table_to_export = word_table && content_kind == "restored" ? word_table.to_h : nil
    # Where words are in a text is not where they are in the masked one.
    messages = messages.map { |m| Monadic::CommonGround.without(m) } if content_kind == "masked"
    if content_kind == "masked" && !remask.empty?
      messages = privacy_remask_messages(messages, remask)
      parameters = privacy_remask_parameters(parameters, remask)
      # Instructions a replaced word made longer than a chat takes would be
      # left out when the file is read: the file is not written.
      own_key = Monadic::OwnInstructions::KEY
      too_long = [parameters, *messages].any? do |holder|
        holder.is_a?(Hash) && holder[own_key].to_s.length > Monadic::OwnInstructions::LIMIT
      end
      raise ArgumentError, "instructions over the limit once their words are replaced" if too_long
    end

    legacy_mode = privacy_export_legacy_mode(encrypt, content_kind)

    # Include parameters + monadic_state alongside messages so the export
    # round-trips a full session (matches the historical local export shape).
    # `parameters` was assembled and remasked above, alongside the messages.
    monadic_state = privacy_export_monadic_state(session)
    origin = Monadic::ChatOrigin.kept(session)
    masked_file = content_kind == "masked" && !remask.empty?
    # Dynamic-skill unlock state, so an imported session restores the skills the
    # model had acquired (reproducibility). This is the ACTIVE export path
    # (the frontend $id("save") handler delegates here), so progressive_tools
    # must be attached to the payload here — not only in the legacy frontend
    # export branch.
    progressive_tools = Monadic::Utils::ProgressiveToolManager.export_unlocked(session)

    # A masked file holds none of the originals anywhere, not only in the
    # message text: everything that goes into it (the app state, what is
    # nested in the messages) is masked, and the file is not
    # written when one is still there.
    if masked_file
      outbound = Monadic::Utils::Privacy::Outbound
      messages = privacy_mask_messages_everywhere(messages, remask)
      parameters = privacy_mask_everywhere(parameters, remask)
      monadic_state = privacy_mask_app_state(monadic_state, remask)
      origin = privacy_mask_everywhere(origin, remask)
      progressive_tools = privacy_mask_everywhere(progressive_tools, remask)
    end

    # The header (plain text even in an encrypted file) and the file name
    # name the app as the exported parameters do: masked in a masked file.
    app_name = parameters.is_a?(Hash) ? parameters["app_name"].to_s : ""
    header = privacy_export_header(app_name, messages)
    filename = privacy_export_filename(app_name, encrypt, content_kind)

    if masked_file
      contents = { "messages" => messages, "parameters" => parameters, "monadic_state" => monadic_state,
                   "progressive_tools" => progressive_tools, "origin" => origin,
                   "header" => header, "filename" => filename }
      left = remask.values.map(&:to_s).reject(&:empty?)
      leaked = privacy_file_strings(contents).any? { |text| outbound.holds_word?(text, left) }
      raise ArgumentError, "a masked value is still in the file" if leaked
    end

    # The images of the work screen the messages name as sent: in both
    # kinds of file (anonymizing is of what is written; what an image shows
    # is the user's to choose), never masked or checked as text.
    sent_images, sent_missing = Monadic::Workbench::Sent.export_table(session[Monadic::Workspace::Chats::SESSION_KEY],
                                                                      messages)

    if encrypt
      passphrase = obj["passphrase"].to_s
      if passphrase.empty?
        send_to_client(connection, {
          "type" => "privacy_export_error",
          "request_id" => export_request_id(obj),
          "error" => "passphrase_required"
        })
        return
      end
      payload = {
        "messages" => messages,
        "parameters" => parameters,
        "origin" => origin
      }
      payload["word_table"] = table_to_export if table_to_export
      payload["tainted"] = true if tainted
      payload["marks_parsed"] = true
      payload["monadic_state"] = monadic_state if monadic_state
      payload["progressive_tools"] = progressive_tools if progressive_tools
      payload["sent_images"] = sent_images unless sent_images.empty?
      payload["sent_images_missing"] = sent_missing unless sent_missing.empty?
      envelope = Monadic::Utils::Privacy::ExportCipher.encrypt(
        header: header, plaintext: payload, passphrase: passphrase
      )
      content = JSON.generate(envelope)
    else
      payload = { "parameters" => parameters, "messages" => messages, "origin" => origin }
      payload["word_table"] = table_to_export if table_to_export
      payload["tainted"] = true if tainted
      payload["marks_parsed"] = true
      payload["monadic_state"] = monadic_state if monadic_state
      payload["progressive_tools"] = progressive_tools if progressive_tools
      payload["sent_images"] = sent_images unless sent_images.empty?
      payload["sent_images_missing"] = sent_missing unless sent_missing.empty?
      content = JSON.pretty_generate(payload)
    end

    send_to_client(connection, {
      "type" => "privacy_export_data",
      "request_id" => export_request_id(obj),
      "mode" => legacy_mode,
      "encrypt" => encrypt,
      "content" => content_kind,
      "filename" => filename,
      "content_base64" => Base64.strict_encode64(content),
      "mime" => "application/json",
      "sent_images_missing" => sent_missing.size
    })
  rescue Monadic::Workbench::Sent::ExportTooLarge => e
    send_to_client(connection, {
      "type" => "privacy_export_error",
      "request_id" => export_request_id(obj),
      "error" => "too_large",
      "image_bytes" => e.message.to_i
    })
  rescue Monadic::Utils::Privacy::ExportCipher::IntegrityError, Monadic::Utils::Privacy::ExportCipher::DecryptionError, ArgumentError,
         Monadic::Utils::Privacy::Outbound::Refused
    send_to_client(connection, {
      "type" => "privacy_export_error",
      "request_id" => export_request_id(obj),
      "error" => "export_failed"
    })
  end

  # How much the images an export of this chat would hold take, for the
  # dialog to say (and whether that nears what a file may hold).
  private def handle_ws_privacy_export_estimate(connection, session)
    estimate = Monadic::Workbench::Sent.estimate(session[Monadic::Workspace::Chats::SESSION_KEY],
                                                 privacy_clean_messages(session[:messages] || []))
    send_to_client(connection, { "type" => "privacy_export_estimate", "image_bytes" => estimate[:bytes],
                                 "near" => estimate[:near] })
  end

  # The page's id for the export it asked for, given back with the answer
  # so the page takes only the answer to the request it is waiting for.
  private def export_request_id(obj)
    id = obj.is_a?(Hash) ? obj["request_id"] : nil
    id.is_a?(String) && id.match?(/\A[\w-]{1,64}\z/) ? id : nil
  end

  # Translate request params (new 2-axis form, or legacy 3-mode form) into
  # the canonical (encrypt, content) tuple. Returns [encrypt:Bool, content:String].
  private def privacy_export_params(obj)
    if obj.key?("encrypt") || obj.key?("content")
      encrypt = obj["encrypt"] == true
      content_kind = (obj["content"] || "restored").to_s
      [encrypt, content_kind]
    else
      legacy = (obj["mode"] || "restored").to_s
      case legacy
      when "encrypted"   then [true,  "restored"]
      when "masked_only" then [false, "masked"]
      else                    [false, "restored"]
      end
    end
  end

  # Map the new (encrypt, content) tuple back to the legacy `mode` string so
  # downstream code (filename hints, telemetry, future migrations) keeps the
  # familiar vocabulary.
  private def privacy_export_legacy_mode(encrypt, content_kind)
    if encrypt
      content_kind == "masked" ? "encrypted_masked" : "encrypted"
    else
      content_kind == "masked" ? "masked_only" : "restored"
    end
  end

  # Parameters carried by a shared export. `parameters` holds free text the
  # user wrote (initial_prompt) and text the run produced (tool_results,
  # tool_calls_message), so a shared copy needs the same treatment as the
  # message bodies: an allow list, then the same remasking.
  #
  # initiate_from_assistant is excluded on purpose — importing it would start
  # an assistant turn by itself (parity with the legacy frontend export).
  PRIVACY_EXPORT_PARAMETER_KEYS = %w[
    app_name display_name model models provider
    temperature max_tokens reasoning_effort
    initial_prompt own_instructions tools ui_language stt_model tts_voice
  ].freeze

  # Parameter values that are free text and must be remasked, not just copied.
  PRIVACY_REMASK_PARAMETER_KEYS = %w[initial_prompt own_instructions].freeze

  private def privacy_export_parameters(session)
    source = session[:parameters].is_a?(Hash) ? session[:parameters] : {}
    source.each_with_object({}) do |(k, v), acc|
      acc[k.to_s] = v if PRIVACY_EXPORT_PARAMETER_KEYS.include?(k.to_s)
    end
  end

  # Apply the registry to the free-text parameters, mirroring the message
  # bodies so a masked export is masked everywhere it carries prose.
  private def privacy_remask_parameters(parameters, registry)
    return parameters if registry.empty? || !parameters.is_a?(Hash)

    sorted = registry.sort_by { |_, v| -v.to_s.length }
    parameters.each_with_object(parameters.dup) do |(k, v), acc|
      next unless PRIVACY_REMASK_PARAMETER_KEYS.include?(k.to_s) && v.is_a?(String)

      acc[k] = privacy_replace_union(v, sorted)
    end
  end

  # Keys a shared export may carry. An allow list rather than a deny list: a
  # message picks up display metadata as features are added (privacy entity
  # tracking, vocabulary resolution), and a deny list ships each new one until
  # someone remembers to exclude it. Two of the keys already present are
  # unshareable — `privacy_known_entities` is the placeholder-to-original
  # table the masking exists to withhold, and `vocabulary_map` resolves to
  # paths on the exporting machine.
  #
  # Adding a key here means asserting it is safe to hand to someone else.
  # Derived from both sides of the round trip: the keys the streaming handler
  # writes into session[:messages], and the keys the import route reads back
  # (session_routes.rb). Dropping one the importer reads would break the round
  # trip; listing one that is never written is dead weight.
  PRIVACY_EXPORT_MESSAGE_KEYS = %w[
    mid role text app_name type lang html active
    thinking tokens images image
    interrupted tools_used verify artifacts workbench_looks workbench_shown workbench_made workbench_revisions
    workbench_picture workbench_pictures workbench_edit_inputs library_readings state_changes
    second_opinion second_opinion_result browser_press ground_changes text_rev
    workbench_runs workbench_runs_omitted workbench_installed
    own_instructions text_erased exchange
  ].freeze

  # Reduce messages to the shared-export schema. Anything not named above is
  # dropped, including the privacy-internal `_privacy*` fields this used to
  # name explicitly.
  # "exchange" is a number of the file's own for a request and its replies,
  # so that the turns are the same where it is read.
  private def privacy_clean_messages(messages, include_runs: false)
    exchanges = Hash.new { |numbers, id| numbers[id] = numbers.size + 1 }
    messages.map do |m|
      next m unless m.is_a?(Hash)

      m = Monadic::Workspace::ErasedText.clean(m)
      id = m[m['role'] == 'user' ? 'request_id' : 'reply_to']
      m = id ? m.merge('exchange' => exchanges[id]) : m.except('exchange')
      kept = m.select { |k, _| PRIVACY_EXPORT_MESSAGE_KEYS.include?(k.to_s) }
      terminal = Monadic::Workbench::Terminal
      runs = terminal.fields(kept) if include_runs
      kept = terminal.without_runs(kept)
      kept.merge!(runs) if include_runs
      # A user message whose reply was stopped: true only.
      kept['reply_stopped'] = true if m['role'] == 'user' && m['reply_stopped'] == true
      edited = Monadic::Workspace::TurnRange.edited_at(m['edited_at'])
      kept['edited_at'] = edited if edited
      # How loud and how long an utterance was, in its checked form only.
      spoken = Monadic::Utils::SpokenTrace.clean(m['spoken'] || m[:spoken])
      kept['spoken'] = spoken if spoken && m['role'] == 'user'
      # What the reply made (the workbench's record), in its checked form only.
      artifacts = Monadic::Workbench::Record.clean(kept.delete('artifacts') || kept.delete(:artifacts))
      kept = kept.merge('artifacts' => artifacts) if artifacts
      looks = Monadic::Workbench::Look::Record.clean(kept.delete('workbench_looks') || kept.delete(:workbench_looks))
      kept = kept.merge('workbench_looks' => looks) if looks
      shown = Monadic::Workbench::Shown.clean(kept.delete('workbench_shown') || kept.delete(:workbench_shown))
      kept = kept.merge('workbench_shown' => shown) if shown
      made = Monadic::Workbench::Made.clean(kept.delete('workbench_made') || kept.delete(:workbench_made))
      kept = kept.merge('workbench_made' => made) if made
      revisions = Monadic::Workbench::Made.clean_revisions(kept.delete('workbench_revisions') || kept.delete(:workbench_revisions))
      kept = kept.merge('workbench_revisions' => revisions) if revisions
      # The images of the work screen it was sent with or sent (their
      # sha256: the file's sent_images holds them).
      pictures = Monadic::Workbench::Picture.clean_all(kept.transform_keys(&:to_s))
      %w[workbench_picture workbench_pictures].each { |key| kept.delete(key) || kept.delete(key.to_sym) }
      kept = kept.merge('workbench_pictures' => pictures) if !pictures.empty? && m['role'] == 'user'
      edits = Monadic::Workbench::EditInputs.clean(kept.delete(Monadic::Workbench::EditInputs::KEY))
      kept = kept.merge(Monadic::Workbench::EditInputs::KEY => edits) if edits
      readings = Monadic::Library::Readings.clean(kept.delete(Monadic::Library::Readings::KEY))
      kept = kept.merge(Monadic::Library::Readings::KEY => readings) if readings
      # The second opinion offered on a reply, and the evaluator's answer.
      offered = Monadic::SecondOpinion.clean_state(kept.delete(Monadic::SecondOpinion::STATE_KEY))
      kept = kept.merge(Monadic::SecondOpinion::STATE_KEY => offered) if offered
      opinion = Monadic::SecondOpinion.clean_result(kept.delete(Monadic::SecondOpinion::RESULT_KEY))
      kept = kept.merge(Monadic::SecondOpinion::RESULT_KEY => opinion) if opinion
      # The button the AI offered to press on a reply, and what became of it.
      press = Monadic::BrowserPress.clean_state(kept.delete(Monadic::BrowserPress::STATE_KEY))
      kept = kept.merge(Monadic::BrowserPress::STATE_KEY => press) if press
      changes = Monadic::TurnState::Form.clean_changes(kept.delete('state_changes') || kept.delete(:state_changes))
      kept = kept.merge('state_changes' => changes) if changes
      # What the chat agreed on by it.
      ground = Monadic::CommonGround.clean(kept.delete(Monadic::CommonGround::KEY))
      kept = kept.merge(Monadic::CommonGround::KEY => ground) if ground
      kept
    end
  end

  # Free-text fields a message can carry. Masking only `text` left the
  # detected values in the others: reasoning quotes the conversation, and the
  # rendered HTML is built from the restored body.
  PRIVACY_REMASK_MESSAGE_FIELDS = %w[text thinking html own_instructions].freeze

  # The originals in text replaced by their placeholders, overlapping
  # occurrences as one (Outbound.replace_union), so no part of an original
  # is left because a longer one was replaced first.
  private def privacy_replace_union(text, registry_pairs)
    Monadic::Utils::Privacy::Outbound.replace_union(text, registry_pairs.map { |placeholder, original| [original.to_s, placeholder.to_s] })
  end

  # Every string in a value masked the same way (the app state, the Session
  # Context and anything nested in the messages of a masked file). keys:
  # the keys of a Hash are what someone said too (the names an app keeps
  # its items by, such as a story's characters), and are masked as well;
  # two keys that would become one refuse the file rather than lose one.
  private def privacy_mask_everywhere(value, registry, depth = 0, keys: false)
    outbound = Monadic::Utils::Privacy::Outbound
    case value
    when String
      # A string that is JSON is masked value by value and written again, so
      # an escaped original ("A\"B") is masked too and the JSON stays valid.
      inner = outbound.json_value(value)
      unless inner.nil?
        raise ArgumentError, "a value is nested as JSON too deeply to be masked" if depth >= outbound::JSON_DEPTH

        return JSON.generate(privacy_mask_everywhere(inner, registry, depth + 1, keys: keys))
      end
      privacy_replace_union(value, registry)
    when Array then value.map { |v| privacy_mask_everywhere(v, registry, depth, keys: keys) }
    when Hash
      value.each_with_object({}) do |(k, v), out|
        masked_key = keys && k.is_a?(String) ? privacy_replace_union(k, registry) : k
        raise ArgumentError, "two names would be the same once masked" if out.key?(masked_key)

        out[masked_key] = privacy_image_hash?(k, v) ? v : privacy_mask_everywhere(v, registry, depth, keys: keys)
      end
    else value
    end
  end

  # A reply's state changes in a masked file: their form (app, kind, key,
  # collection, id, op) stays, so the file imports; data is masked, keys
  # and all.
  private def privacy_mask_state_changes(changes, registry)
    return changes unless changes.is_a?(Array)

    changes.map do |change|
      next change unless change.is_a?(Hash) && change.key?('data')

      change.merge('data' => privacy_mask_everywhere(change['data'], registry, keys: true))
    end
  end

  # The app state of a masked file: its form (the app's name, the state's
  # key, the envelope's fields) stays as it is, so the file imports; what
  # the app kept in it (data) is masked, the names it keeps items by among it.
  private def privacy_mask_app_state(state, registry)
    return state unless state.is_a?(Hash)

    state.transform_values do |entries|
      next entries unless entries.is_a?(Hash)

      entries.transform_values do |entry|
        next privacy_mask_everywhere(entry, registry, keys: true) unless entry.is_a?(Hash)

        entry.to_h do |field, value|
          [field, field.to_s == "data" ? privacy_mask_everywhere(value, registry, keys: true) : value]
        end
      end
    end
  end

  # Fields of a message that are its protocol, not what anyone said: kept
  # as they are in a masked file (a role spelled like a marked word stays a
  # role). Only at the message's own level; inside a message's content or
  # the app state every string is masked.
  PRIVACY_MESSAGE_PROTOCOL_KEYS = %w[mid role type app_name lang active].freeze

  private def privacy_mask_messages_everywhere(messages, registry)
    messages.map do |m|
      next privacy_mask_everywhere(m, registry) unless m.is_a?(Hash)

      m.each_with_object({}) do |(k, v), out|
        out[k] = if PRIVACY_MESSAGE_PROTOCOL_KEYS.include?(k.to_s)
                   v
                 elsif k.to_s == Monadic::TurnState::Form::STATE_CHANGES_KEY
                   privacy_mask_state_changes(v, registry)
                 else
                   privacy_mask_everywhere(v, registry)
                 end
      end
    end
  end

  # Whether v is the sha256 of an image a record names (k says so): no
  # one's words, kept as it is so that the record still names its image.
  PRIVACY_IMAGE_HASH_KEYS = %w[sha256 image_sha256].freeze
  private def privacy_image_hash?(key, value)
    PRIVACY_IMAGE_HASH_KEYS.include?(key.to_s) && value.is_a?(String) && value.match?(/\A\h{64}\z/)
  end

  # The strings a masked file says (message protocol fields aside), for the
  # last check that no original is left.
  private def privacy_file_strings(contents)
    strings = []
    collect = lambda do |value|
      case value
      when String
        strings << value
        inner = Monadic::Utils::Privacy::Outbound.json_value(value)
        collect.call(inner) unless inner.nil?
      when Array then value.each { |v| collect.call(v) }
      when Hash then value.each { |k, v| strings << k.to_s; collect.call(v) unless privacy_image_hash?(k, v) }
      end
    end
    contents.each do |key, value|
      if key == "messages" && value.is_a?(Array)
        value.each do |m|
          next collect.call(m) unless m.is_a?(Hash)

          m.each { |k, v| collect.call(v) unless PRIVACY_MESSAGE_PROTOCOL_KEYS.include?(k.to_s) }
        end
      else
        collect.call(value)
      end
    end
    strings
  end

  # Substitute original values back to placeholders for masked_only export.
  # Sort registry by value length descending to avoid partial-match issues
  # ("Smith" inside "John Smith" must be replaced last).
  private def privacy_remask_messages(messages, registry)
    return messages if registry.empty?
    sorted = registry.sort_by { |_, v| -v.to_s.length }
    messages.map do |m|
      next m unless m.is_a?(Hash)

      remasked = PRIVACY_REMASK_MESSAGE_FIELDS.each_with_object({}) do |field, acc|
        value = m[field]
        next unless value.is_a?(String)

        acc[field] = privacy_replace_union(value, sorted)
      end

      remasked.empty? ? m : m.merge(remasked)
    end
  end

  # Serialize session monadic_state for the export payload. Mirrors the
  # /monadic_state HTTP endpoint shape (used by the legacy local export) so
  # exports remain round-trippable through the existing import path. Returns
  # nil when there is no monadic_state to include.
  # Keys that sit alongside the app namespaces in session[:monadic_state] but
  # hold something else: `privacy` is the registry, which RD-1 says is never
  # persisted; `conversation_context` and `context_schema` are what files of
  # earlier versions kept there, never app state.
  PRIVACY_STATE_RESERVED_KEYS = %w[privacy conversation_context context_schema].freeze

  private def privacy_export_monadic_state(session)
    state = session[:monadic_state]
    return nil unless state.is_a?(Hash)
    serializable = state.each_with_object({}) do |(app_key, app_data), result|
      next if PRIVACY_STATE_RESERVED_KEYS.include?(app_key.to_s)
      next unless app_data.is_a?(Hash)

      # Only namespaces whose entries carry the state envelope round-trip.
      entries = app_data.select do |_key, entry|
        entry.is_a?(Hash) && (entry.key?(:data) || entry.key?("data"))
      end
      next if entries.empty?

      result[app_key.to_s] = entries
    end
    serializable.empty? ? nil : serializable
  end

  # Build a non-secret header for the envelope. Stays in plaintext so users
  # can identify exports without decrypting (header_sha256 protects against
  # tampering).
  private def privacy_export_header(app_name, messages)
    app_name = "unknown" if app_name.to_s.empty?
    {
      "schema_version" => Monadic::Utils::Privacy::ExportCipher::SCHEMA_VERSION,
      "created_at" => Time.now.utc.iso8601,
      "app_name" => app_name,
      "monadic_version" => (defined?(Monadic::VERSION) ? Monadic::VERSION : "unknown"),
      "message_count" => messages.length
    }
  end

  # File extension scheme matches the legacy 3-mode names so older importers
  # keep recognising the files. New combinations reuse the closest legacy
  # extension (encrypted_masked → .mcp-privacy.json since it is encrypted).
  PRIVACY_EXPORT_EXTENSION = {
    "encrypted"        => ".mcp-privacy.json",
    "encrypted_masked" => ".mcp-privacy.json",
    "masked_only"      => ".masked.json",
    "restored"         => ".plain.json"
  }.freeze

  private def privacy_export_filename(app_name, encrypt, content_kind)
    safe_app = app_name.gsub(/[^a-zA-Z0-9_-]/, "_")
    safe_app = "monadic" if safe_app.empty?
    ts = Time.now.strftime("%Y%m%d-%H%M%S")
    legacy = privacy_export_legacy_mode(encrypt, content_kind)
    ext = PRIVACY_EXPORT_EXTENSION[legacy] || ".plain.json"
    # Plain + restored is the only combination that actually deposits raw
    # PII on disk (encrypted-restored is sealed; masked never had it).
    # Tag the filename so the file is recognisable in mixed downloads
    # before anyone opens it — saves a step in the "did I just attach the
    # wrong export?" UX.
    suffix = (!encrypt && content_kind == "restored") ? "-PRIVATE" : ""
    "#{safe_app}-#{ts}#{suffix}#{ext}"
  end

  # Whether a system message the user writes holds a word this chat hides.
  # System messages are sent as written, so the last check before a request
  # leaves would refuse every later request of the chat; such text is
  # refused when it is written instead.
  def hidden_word_in_system_text?(text, session)
    outbound = Monadic::Utils::Privacy::Outbound
    outbound.holds_word?(text.to_s, outbound.terms_of(session))
  rescue Monadic::Utils::Privacy::Outbound::Refused
    true
  end

  SYSTEM_TEXT_MARKED = 'A system message is sent as written, so it cannot hold a word this chat hides. ' \
                       'Nothing was changed.'
end
