# frozen_string_literal: true

require "json"
require_relative "../agents/audio_analysis_agent"
require_relative "../consent/tool_offers"
require_relative "../utils/shared_path_guard"
require_relative "../workbench/chat_output"
require_relative "../workbench/media_item"
require_relative "../workbench/run_record"

module MonadicSharedTools
  # An interpretive critique of a recording, by Gemini, which is sent the
  # audio once the user agreed: the tool of the `music_critique` group (Registry), and the
  # prompt and model the Music Analyst app's critique uses. Gemini only
  # (AudioAnalysisAgent), so only an app on Gemini imports the group.
  module MusicCritique
    TOOL = "critique_music"
    # Its kind of offer (Consent::ToolOffers).
    KIND = "music_critique"
    # The record of a critique in its run folder: what it was made from,
    # and the critique.
    RECORD = "critique.json"
    FOCUS_CHARS = 300

    NO_ITEM = "❌ Give the id of a recording on the work screen."
    NOT_AUDIO = "❌ A critique is of a recording (audio). For a MIDI file, measure its features instead (measure_music)."
    NO_KEY = "❌ The critique was not made: no Gemini API key is set. Nothing was sent."
    IN_VOICE = "❌ A critique is asked for with the user's agreement in a typed chat. Nothing was sent. Tell the " \
               "user they can ask for it there."
    OFFERED = "Nothing was sent yet. Gemini is asked only when the user agrees: they see a button on this reply " \
              "that says what would be sent and where. Tell the user briefly, do not call this tool again in this " \
              "reply, and when their next message agrees, call it again with the same item and focus."
    ANOTHER = "❌ Nothing was sent: the user agreed to a critique of another recording or focus. Call it with " \
              "what they agreed to, or tell them."
    ALREADY = "❌ Nothing was sent: the user's agreement in this message was already used. Tell the user; they " \
              "can ask again."
    LOST = "❌ The recording went out to Gemini, but whether a critique was made is not known: no answer came " \
           "back. It is not asked for again on the same agreement. Tell the user; they can ask again."
    NOT_KEPT = "This critique could not be kept in the chat's folder, so asking for it again would ask Gemini again."
    REUSED = "This is the critique made earlier in this chat for the same recording and focus; nothing was sent again."

    module Tools
      # Fallback Gemini model for qualitative critique when the SSOT default is
      # unavailable. Must support audio input; gemini-3.8-flash does.
      CRITIQUE_MODEL_FALLBACK = "gemini-3.8-flash"

      # critique_audio is for real audio only; MIDI has no waveform to "listen" to.
      CRITIQUE_AUDIO_EXTS = %w[mp3 mpeg m4a mp4 wav ogg flac].freeze

      # Gemini's critique of the recording that is the work screen item
      # `item` (its id; one the user put there). A critique of the same
      # recording and focus made earlier in the chat is given again.
      # Otherwise the audio goes to Gemini only with the user's agreement
      # (Consent::ToolOffers): the call offers, the user's next message
      # agrees with the button on the reply, and the call of that
      # message's turn for the same recording, focus and model sends it,
      # at most once for an agreement.
      def critique_music(item:, focus: nil, session: nil, workbench: nil)
        return MusicCritique::NO_ITEM if item.to_s.strip.empty?

        found = Monadic::Workbench::MediaItem.found(workbench, item, kinds: %w[audio midi], placed_by_user: true)
        return MusicCritique::NOT_AUDIO unless found[:kind] == "audio" && CRITIQUE_AUDIO_EXTS.include?(File.extname(found[:name].to_s).delete_prefix(".").downcase)

        focus = focus.to_s.strip.gsub(/\s+/, " ")[0, MusicCritique::FOCUS_CHARS]
        model = critique_model
        made_from = { "chat_id" => workbench.chat_id, "sha256" => found[:sha256], "provider" => "gemini",
                      "model" => model, "focus" => focus }
        target = Monadic::Consent::ToolOffers::Target.new(kind: MusicCritique::KIND, subject: found[:name], to: "Gemini",
                                                          model: model, about: focus,
                                                          match: made_from.merge("item" => item.to_s))
        earlier = Monadic::Workbench::RunRecord.find(workbench.chat_id, MusicCritique::RECORD, made_from)
        if earlier
          # An agreement to this very critique has nothing left to send.
          critique_take(workbench, target)
          return "#{earlier[:record]['critique']}\n\n#{MusicCritique::REUSED}"
        end
        return MusicCritique::NO_KEY unless critique_key?

        agreed = critique_offers.accepted(workbench.chat_id, workbench.request_id)
        return critique_offered(workbench, target) unless agreed&.target&.same?(target)

        result = AudioAnalysisAgent.request(
          audio_path: critique_path(found), prompt: build_critique_prompt(focus), model: model, sha256: found[:sha256],
          before_send: -> { !critique_take(workbench, target).nil? }
        )
        critique_told(result, made_from, found, model, session, workbench)
      rescue Monadic::Workbench::MediaItem::Refused => e
        "❌ The critique was not made: #{e.message}"
      end

      private

      def critique_offers = Monadic::Consent::ToolOffers

      def critique_take(workbench, target)
        critique_offers.take(workbench.chat_id, workbench.request_id, target,
                             tab: workbench.tab, generation: workbench.generation)
      end

      def critique_key?
        key = defined?(CONFIG) ? CONFIG["GEMINI_API_KEY"] : ENV.fetch("GEMINI_API_KEY", nil)
        !key.to_s.strip.empty?
      end

      # A call the user did not agree to: an offer, in a typed chat whose
      # message did not already agree to something.
      def critique_offered(workbench, target)
        if critique_offers.answered?(workbench.chat_id, workbench.request_id)
          return critique_offers.accepted(workbench.chat_id, workbench.request_id) ? MusicCritique::ANOTHER : MusicCritique::ALREADY
        end
        return MusicCritique::IN_VOICE if workbench.respond_to?(:voice) && workbench.voice

        made = critique_offers.offer(chat_id: workbench.chat_id, request_id: workbench.request_id, target: target,
                                     tab: workbench.tab, generation: workbench.generation)
        made ? MusicCritique::OFFERED : critique_offers::NO_PAGE
      end

      # What the model is told of how the request ended.
      def critique_told(result, made_from, found, model, session, workbench)
        case result.status
        when :done
          kept = begin
            keep_critique(made_from, result.text, session, workbench)
          rescue StandardError
            nil
          end
          note = "This critique was made by Gemini (#{model}) from the recording #{found[:name]}."
          kept ? "#{result.text}\n\n#{note}" : "#{result.text}\n\n#{note} #{MusicCritique::NOT_KEPT}"
        when :unknown then MusicCritique::LOST
        when :not_sent then "❌ The critique was not made: #{result.text}. Nothing was sent."
        else "❌ The critique was not made: #{result.text}"
        end
      end

      # Where this process reads the item's file.
      def critique_path(found)
        return found[:record][:path] if found[:record]

        Monadic::Utils::SharedPathGuard.resolve_in_shared(found[:path], must_exist: false)
      end

      # Keeps the critique with what it was made from, in a run folder of
      # the chat's folder, so that the same critique is not sent for again.
      def keep_critique(made_from, text, session, workbench)
        app_name = (session.dig(:parameters, "app_name") if session.respond_to?(:dig)) || self.class.name
        job = Monadic::Workbench::ChatOutput.run_folder(session: session, workbench: workbench, app_name: app_name)
        Monadic::Workbench::RunRecord.write(job, MusicCritique::RECORD, made_from.merge("critique" => text)) if job
      end

      # Resolve the audio-capable Gemini model from the SSOT (providerDefaults),
      # falling back to a known-good model, as the agents do (ModelSpec accessor
      # + hardcoded fallback).
      def critique_model
        if defined?(Monadic::Utils::ModelSpec)
          Monadic::Utils::ModelSpec.default_audio_model("gemini") || CRITIQUE_MODEL_FALLBACK
        else
          CRITIQUE_MODEL_FALLBACK
        end
      rescue StandardError
        CRITIQUE_MODEL_FALLBACK
      end

      def build_critique_prompt(focus)
        prompt = <<~PROMPT
          You are an expert music critic and performance analyst. Listen to the audio and write an interpretive, qualitative critique of the MUSIC and PERFORMANCE.

          Cover, as applicable:
          - Overall character, mood, and emotional arc
          - A *tentative* sense of genre / style (hedged, never a firm label — see below) and the instruments you can clearly identify by ear
          - Performance qualities: expression, dynamics, phrasing, articulation, timing/groove, energy, and ensemble interplay
          - Notable strengths and any weaknesses
          - A concise overall evaluation

          Honesty about limits (mention these only if relevant or asked):
          - Do NOT assess audio fidelity, mix/mastering, stereo imaging, or the quality of the production — the audio reaches you as roughly 16 kHz mono and is unsuitable for ANY sound-quality or production judgement. Comment on the playing, never on the recording.
          - Do NOT state exact BPM, key, or pitch in Hz/cents as measured facts; those come from the objective feature-analysis tool. You may describe tempo and tonality impressionistically (e.g. "a relaxed, moderate tempo").
          - Describe only what you can actually hear in this recording. Do NOT invent details — do not name techniques or events that are not actually present. When an observation is uncertain, hedge it ("seems to", "possibly") or leave it out rather than stating it with confidence. You may point to specific passages or moments, but only when you are confident they are accurate.

          Instrumentation — be especially careful, because confident mistakes here are the most common and the most damaging:
          - Name an instrument ONLY when you can clearly and directly hear it in THIS recording. Do NOT infer instruments from the genre, the style, or what a "typical" or "standard" ensemble for this kind of music would include. Convention is not evidence.
          - When you are unsure what an instrument is, describe the SOUND instead of committing to a name — its register, timbre, and role (e.g. "a low, sustained bass-register part", "a bright plucked-string lead", "drums/percussion") — or simply leave it out. Never upgrade an uncertain impression into a definite instrument name.
          - Prefer under-counting to over-counting: do not assemble a fuller band than you can actually hear. Listing only the parts you are sure of is correct; if useful, you may add that other parts could be present but cannot be confirmed by ear. Missing a faint part is far better than inventing one that is not there.
          - The same caution applies to effects and signal processing (wah, envelope filter, delay, chorus, etc.): do not assert their use. Textures produced by playing technique alone — fluid legato runs, bends, vibrato, picking dynamics — can closely resemble a filter sweep or other processing. When unsure, describe the texture itself instead of naming an effect, or hedge the attribution explicitly.

          Candor and balance — a critique that only praises is incomplete:
          - Always include BOTH notable strengths AND concrete weaknesses, each grounded in something you actually heard (a specific passage, tendency, or moment). If you genuinely find no weakness worth noting, say so explicitly — do not pad the critique with extra praise instead.
          - When you notice instability — timing that rushes or drags, pitch that drifts, uneven articulation, blurred runs — point it out plainly and concretely. A real flaw named precisely is more valuable to the performer than tact; never soften a real observation into a compliment.

          Genre, style, and other interpretive labels — calibrate your confidence:
          - Genre/style is an INFERENCE, not something you can hear directly. Do NOT commit to a single definitive label. Offer it tentatively — hedge it ("feels like", "leans toward", "has the energy of") or give two plausible candidates — never state one genre as a fact.
          - Impressionistic descriptions of the feel are welcome and encouraged ("a bluesy, hard-driving feel", "a relaxed, swung groove"); taxonomic pronouncements ("this is funk-rock") are not. The same caution applies to era, influences, and the performer's intent — these are guesses, so mark them as guesses.
          - Keep what you HEAR separate from what you INFER. Be specific and confident about the audible performance — articulation, dynamics, phrasing, timing/groove, energy, ensemble interplay; those you can defend. Be explicitly tentative about anything derived from it (genre, era, influences). Vivid, concrete description of the playing is the goal — calibrate the labels, do not flatten the prose.

          Write clear prose, not a filled-in form. Respond in the user's language.
        PROMPT
        prompt += "\nAdditional focus requested by the user: #{focus}\n" if focus && !focus.to_s.strip.empty?
        prompt
      end
    end
  end
end
