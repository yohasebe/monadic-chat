# frozen_string_literal: true

require "digest"
require_relative "../consent/tool_offers"
require_relative "../utils/openai_audio_speech"
require_relative "../utils/shared_path_guard"
require_relative "../utils/speech_parts"
require_relative "../workbench/chat_output"
require_relative "../workbench/media_item"
require_relative "../workbench/run_record"

module MonadicSharedTools
  # A text file of the work screen read aloud into one audio file, by the
  # audio model of the chat's own provider: the tool of the `speech_file`
  # group (Registry). OpenAI only (Monadic::Utils::OpenAIAudioSpeech), so
  # only an app on OpenAI imports the group.
  #
  # The text goes out in parts (SpeechParts), each in a request of its
  # own, with the user's agreement to that version of the file, that voice
  # and that many requests at most: a part is asked for once, and the first
  # one that is not read ends the run with no file.
  module SpeechFile
    TOOL = "make_speech_file"
    # Its kind of offer (Consent::ToolOffers).
    KIND = "speech_file"
    PROVIDER = "openai"
    TO = "OpenAI"
    EXTENSIONS = %w[.txt .md].freeze
    FORMAT = "mp3"
    # The longest text taken, and the most requests one agreement covers.
    CHARACTERS = 10_000
    REQUESTS = 30
    # Used when the catalog names no default voice for the model.
    VOICE_FALLBACK = "coral"
    # The record of a speech file in its run folder: what it was made
    # from, and the file.
    RECORD = "speech.json"

    NO_ITEM = "❌ Give the id of a text file on the work screen."
    NOT_TEXT = "❌ Nothing was sent: a speech file is made from a text file (.txt or .md) on the work screen. " \
               "For other text, put it on the work screen as a text file first."
    NOT_READ = "❌ Nothing was sent: the file could not be read as text."
    EMPTY = "❌ Nothing was sent: there is nothing to read aloud in the file."
    TOO_LONG = "❌ Nothing was sent: the text is too long (at most #{CHARACTERS} characters and #{REQUESTS} " \
               "requests for one file). Tell the user; a shorter file can be read."
    NO_KEY = "❌ The speech file was not made: no OpenAI API key is set. Nothing was sent."
    IN_VOICE = "❌ A speech file is made with the user's agreement in a typed chat. Nothing was sent. Tell the " \
               "user they can ask for it there."
    OFFERED = "Nothing was sent yet. The file is read aloud only when the user agrees: they see a button on this " \
              "reply that names the file, its length, the voice and how many requests it takes at most. Tell the " \
              "user briefly, do not call this tool again in this reply, and when their next message agrees, call " \
              "it again with the same item and voice."
    ANOTHER = "❌ Nothing was sent: the user agreed to something else in this message (another file, another " \
              "version of it or another voice). Call it with what they agreed to, or tell them; they can ask again."
    ALREADY = "❌ Nothing was sent: the user's agreement in this message was already used. Tell the user; they " \
              "can ask again."
    REUSED = "This is the speech file made earlier in this chat from the same text and voice; nothing was sent again."

    module Tools
      # One audio file of the text file that is the work screen item `item`
      # (its id), read in `voice`. A file made earlier in the chat from the
      # same text and voice is shown again. Otherwise the text goes to the
      # audio model only with the user's agreement (Consent::ToolOffers):
      # the call offers, the user's next message agrees with the button on
      # the reply, and the call of that message's turn for the same file,
      # version and voice sends its parts, each once.
      def make_speech_file(item:, voice: nil, session: nil, workbench: nil)
        return SpeechFile::NO_ITEM if item.to_s.strip.empty?

        plan = speech_plan(item.to_s.strip, voice, workbench)
        return plan if plan.is_a?(String)

        earlier = speech_made_earlier(plan, workbench)
        if earlier
          # An agreement to this very file has nothing left to send.
          speech_take(workbench, plan[:target])
          return "#{earlier}\n\n#{SpeechFile::REUSED}"
        end
        return SpeechFile::NO_KEY if speech_key.empty?

        agreed = speech_offers.accepted(workbench.chat_id, workbench.request_id)
        return speech_offered(workbench, plan[:target]) unless agreed&.target&.same?(plan[:target])

        speech_read(plan, session, workbench)
      rescue Monadic::Workbench::MediaItem::Refused => e
        "❌ The speech file was not made: #{e.message}"
      end

      private

      def speech_offers = Monadic::Consent::ToolOffers

      def speech_take(workbench, target)
        speech_offers.take(workbench.chat_id, workbench.request_id, target,
                           tab: workbench.tab, generation: workbench.generation)
      end

      def speech_key
        (defined?(CONFIG) ? CONFIG["OPENAI_API_KEY"] : ENV.fetch("OPENAI_API_KEY", nil)).to_s.strip
      end

      # What would be read, as the button shows it and as it is sent:
      # { name:, parts:, voice:, made_from:, target: }; or why not (a
      # String). The parts are those of the file's bytes at the version on
      # the work screen.
      def speech_plan(item, voice, workbench)
        found = Monadic::Workbench::MediaItem.found(workbench, item, kinds: %w[text])
        return SpeechFile::NOT_TEXT unless SpeechFile::EXTENSIONS.include?(File.extname(found[:name].to_s).downcase)

        text = speech_text(found) or return SpeechFile::NOT_READ
        speech = Monadic::Utils::OpenAIAudioSpeech
        parts = Monadic::Utils::SpeechParts.split(text).select { |part| speech.speakable?(part) }
        return SpeechFile::EMPTY if parts.empty?
        return SpeechFile::TOO_LONG if text.length > SpeechFile::CHARACTERS || parts.size > SpeechFile::REQUESTS

        voice = speech_voice(voice)
        return voice[:refused] if voice[:refused]

        made_from = { "chat_id" => workbench.chat_id, "sha256" => found[:sha256], "provider" => SpeechFile::PROVIDER,
                      "model" => speech::MODEL, "voice" => voice[:name], "format" => SpeechFile::FORMAT,
                      "parts" => Digest::SHA256.hexdigest(parts.join("\u0000")) }
        target = Monadic::Consent::ToolOffers::Target.new(
          kind: SpeechFile::KIND, subject: found[:name], to: SpeechFile::TO, model: speech::MODEL,
          voice: voice[:name], characters: text.length.to_s, requests: parts.size.to_s,
          match: made_from.merge("item" => item, "requests" => parts.size)
        )
        { name: found[:name], parts: parts, voice: voice[:name], made_from: made_from, target: target }
      end

      # The file's text: its bytes, which are those of the version on the
      # work screen and valid UTF-8; or nil.
      def speech_text(found)
        path = found[:record] ? found[:record][:path] : Monadic::Utils::SharedPathGuard.resolve_in_shared(found[:path])
        bytes = path && Monadic::Utils::SharedPathGuard.read_bytes!(path)
        return nil unless bytes && Digest::SHA256.hexdigest(bytes) == found[:sha256]

        text = bytes.dup.force_encoding(Encoding::UTF_8)
        text.valid_encoding? ? text.delete_prefix("﻿") : nil
      rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError
        nil
      end

      # { name: } of the voice asked for (the model's default without one),
      # or { refused: } with the voices there are: a voice the model does
      # not have is never read in another.
      def speech_voice(asked)
        model = Monadic::Utils::OpenAIAudioSpeech::MODEL
        voices = Array(Monadic::Utils::ModelSpec.get_model_property(model, "tts_voices")).map(&:to_s)
        default = Monadic::Utils::ModelSpec.get_model_property(model, "tts_default_voice") || voices.first ||
                  SpeechFile::VOICE_FALLBACK
        name = asked.to_s.strip.downcase
        return { name: default.to_s } if name.empty?
        return { name: name } if voices.include?(name)

        { refused: "❌ Nothing was sent: there is no voice \"#{name[0, 40]}\". The voices are: #{voices.join(', ')}." }
      end

      # A call the user did not agree to: an offer, in a typed chat whose
      # message did not already agree to something.
      def speech_offered(workbench, target)
        if speech_offers.answered?(workbench.chat_id, workbench.request_id)
          return speech_offers.accepted(workbench.chat_id, workbench.request_id) ? SpeechFile::ANOTHER : SpeechFile::ALREADY
        end
        return SpeechFile::IN_VOICE if workbench.respond_to?(:voice) && workbench.voice

        made = speech_offers.offer(chat_id: workbench.chat_id, request_id: workbench.request_id, target: target,
                                   tab: workbench.tab, generation: workbench.generation)
        made ? SpeechFile::OFFERED : speech_offers::NO_PAGE
      end

      # The parts read in order, each asked for once: the agreement is
      # taken when the first request is about to be made, and before each
      # one after it the reply must still be running on its connection. The
      # first part that is not read ends the run; the file is kept only
      # when every part was read.
      def speech_read(plan, session, workbench)
        speech = Monadic::Utils::OpenAIAudioSpeech
        post = speech.post_with(speech_key)
        audio = "".b
        taken = nil
        plan[:parts].each_with_index do |part, index|
          if index.zero?
            taken = speech_take(workbench, plan[:target]) or return SpeechFile::ALREADY
          elsif !speech_offers.going?(taken, workbench.request_id, tab: workbench.tab, generation: workbench.generation)
            return speech_stopped(plan, index, "stopped")
          end
          result = speech.once(part, voice: plan[:voice], format: SpeechFile::FORMAT, style: nil, post: post)
          return speech_stopped(plan, index, result[:reason]) unless result[:audio]

          audio << result[:audio]
        end
        speech_kept(plan, audio, session, workbench)
      end

      # What the model is told when part number index (from 0) was not read.
      def speech_stopped(plan, index, reason)
        total = plan[:parts].size
        before = "#{index} of #{total} parts were read"
        after = "The parts after it were not sent, and no file was made. It is not sent again on the same " \
                "agreement. Tell the user; asking again starts from the beginning and sends every part again."
        case reason
        when "stopped"
          "❌ The speech file was not made: #{before}, and then the answer was stopped or the page connected again. " \
            "Part #{index + 1} and the parts after it were not sent, and no file was made. Tell the user; asking " \
            "again starts from the beginning and sends every part again."
        when "unreachable"
          "❌ The speech file was not made: #{before}; part #{index + 1} went out to #{SpeechFile::TO}, but no " \
            "answer came back, so whether it was read is not known. #{after}"
        else
          "❌ The speech file was not made: #{before}; part #{index + 1} was not read (#{reason}). #{after}"
        end
      end

      # The audio kept in a run folder of the chat with what it was made
      # from, and shown on the work screen.
      def speech_kept(plan, audio, session, workbench)
        app_name = (session.dig(:parameters, "app_name") if session.respond_to?(:dig)) || self.class.name
        output = Monadic::Workbench::ChatOutput
        job = output.run_folder(session: session, workbench: workbench, app_name: app_name)
        return "❌ The text was read, but the audio could not be kept: the chat has no folder for it." unless job

        name = "#{File.basename(plan[:name].to_s, '.*')}.#{SpeechFile::FORMAT}"
        path = output.keep(job, name, audio)
        record = plan[:made_from].merge("file" => name, "audio_sha256" => Digest::SHA256.hexdigest(audio))
        Monadic::Workbench::RunRecord.write(job, SpeechFile::RECORD, record)
        said = output.said("The speech file", path, shown: output.show(path, workbench))
        "#{said}\n\nIt was read by #{SpeechFile::TO} (#{plan[:made_from]['model']}) in the voice #{plan[:voice]}, " \
          "from #{plan[:name]}, in #{plan[:parts].size} requests."
      rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError
        output.drop_if_empty(job)
        "❌ The text was read, but the audio could not be kept in the chat's folder."
      end

      # What the model is told of the file made earlier from the same text
      # and voice, shown again; nil when there is none, or its audio is not
      # there as it was kept.
      def speech_made_earlier(plan, workbench)
        earlier = Monadic::Workbench::RunRecord.find(workbench.chat_id, SpeechFile::RECORD, plan[:made_from]) or return nil
        name = earlier[:record]["file"]
        return nil unless name.is_a?(String) && File.basename(name) == name

        path = File.join(earlier[:job][:relative], name)
        real = Monadic::Workspace::Folders.real_path(path) or return nil
        bytes = Monadic::Utils::SharedPathGuard.read_bytes!(real)
        return nil unless Digest::SHA256.hexdigest(bytes) == earlier[:record]["audio_sha256"]

        output = Monadic::Workbench::ChatOutput
        output.said("The speech file", path, shown: output.show(path, workbench))
      rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError
        nil
      end
    end
  end
end
