require "json"
require_relative "environment"

module Monadic
  module Utils
    class ModelSpec
      class << self
        # The user's models.json, where the config folder is in this mode
        # (the page's /api/models reads the same file).
        def user_models_path
          File.join(Monadic::Utils::Environment.config_path, "models.json")
        end

        def load_spec
          return @spec if @spec
          begin
            js_content = read_model_spec_js
            base_spec = js_content ? extract_js_object(js_content, "modelSpec") : {}

            # Then, apply overrides from models.json if it exists
            override_path = user_models_path
            merged_spec = if File.exist?(override_path)
              begin
                override_spec = JSON.parse(File.read(override_path))
                # Deep merge the override spec into base spec
                deep_merge_specs(base_spec, override_spec)
              rescue JSON::ParserError => e
                puts "Warning: Failed to parse models.json: #{e.message}"
                base_spec
              end
            else
              base_spec
            end
            # Return normalized spec for caching
            @spec = normalize_spec(merged_spec)
          rescue JSON::ParserError => e
            puts "Warning: Failed to parse model_spec.js: #{e.message}"
            @spec = {}
          end
          @spec
        end
        
        def deep_merge_specs(base, override)
          override.each do |model_name, model_override|
            if base.key?(model_name)
              # Model exists, merge properties
              model_override.each do |prop, value|
                base[model_name][prop] = value
              end
            else
              # New model, add it
              base[model_name] = model_override
            end
          end
          base
        end

        def get_model_spec(model_name)
          resolved_name = resolve_model_alias(model_name)
          load_spec[resolved_name] || {}
        end

        # Normalize model name by removing date suffixes
        # Examples:
        #   gpt-5-2025-08-07 -> gpt-5
        #   claude-sonnet-4-5-20250929 -> claude-sonnet-4-5
        #   gemini-2.5-flash-002 -> gemini-2.5-flash
        #   command-a-vision-07-2025 -> command-a-vision
        def normalize_model_name(model_name)
          return model_name unless model_name.is_a?(String)

          # YYYY-MM-DD format (OpenAI, xAI)
          if model_name =~ /-\d{4}-\d{2}-\d{2}$/
            return model_name.sub(/-\d{4}-\d{2}-\d{2}$/, '')
          end

          # YYYYMMDD format (Claude) - validate it's a real date
          if model_name =~ /-(\d{8})$/
            date_str = $1
            year = date_str[0..3].to_i
            month = date_str[4..5].to_i
            day = date_str[6..7].to_i
            if year >= 2020 && year <= 2030 && month >= 1 && month <= 12 && day >= 1 && day <= 31
              return model_name.sub(/-\d{8}$/, '')
            end
          end

          # MM-YYYY format (Cohere)
          if model_name =~ /-(\d{2})-(\d{4})$/
            month = $1.to_i
            year = $2.to_i
            if year >= 2020 && year <= 2030 && month >= 1 && month <= 12
              return model_name.sub(/-\d{2}-\d{4}$/, '')
            end
          end

          # MM-DD format (Gemini) - heuristic check
          if model_name =~ /-(\d{2})-(\d{2})$/
            first = $1.to_i
            second = $2.to_i
            if first >= 1 && first <= 12 && second >= 1 && second <= 31
              return model_name.sub(/-\d{2}-\d{2}$/, '')
            end
          end

          # -exp-MMDD format (Gemini experimental)
          if model_name =~ /-exp-(\d{2})(\d{2})$/
            month = $1.to_i
            day = $2.to_i
            if month >= 1 && month <= 12 && day >= 1 && day <= 31
              return model_name.sub(/-exp-\d{4}$/, '')
            end
          end

          # YYMM format (Mistral) - 2509 means 2025-09
          if model_name =~ /-(\d{4})$/
            date_str = $1
            yy = date_str[0..1].to_i
            mm = date_str[2..3].to_i
            # Validate: year 20-30 (2020-2030), month 01-12
            if yy >= 20 && yy <= 30 && mm >= 1 && mm <= 12
              return model_name.sub(/-\d{4}$/, '')
            end
          end

          # -NNN format (Gemini version numbers like -001, -002)
          if model_name =~ /-\d{3}$/
            return model_name.sub(/-\d{3}$/, '')
          end

          model_name
        end

        # Resolve model name to handle aliases
        # If dated model doesn't exist in spec, try base model
        def resolve_model_alias(model_name)
          return model_name unless model_name.is_a?(String)

          spec = load_spec

          # If model exists directly, use it
          return model_name if spec.key?(model_name)

          # Try normalized (dateless) version
          base_name = normalize_model_name(model_name)
          return base_name if base_name != model_name && spec.key?(base_name)

          # Return original if no match found
          model_name
        end

        # Check if a model exists in model_spec.js
        # Handles both direct model names and dated versions that resolve to base models
        def model_exists?(model_name)
          return false unless model_name.is_a?(String)
          return false if model_name.strip.empty?

          spec = load_spec

          # Check if model exists directly
          return true if spec.key?(model_name)

          # Check if normalized (dateless) version exists
          base_name = normalize_model_name(model_name)
          return true if base_name != model_name && spec.key?(base_name)

          false
        end

        # Whether the spec has an entry under exactly this name. Unlike
        # model_exists?, a dated variant does not count by its base name.
        def registered?(model_name)
          model_name.is_a?(String) && load_spec.key?(model_name)
        end

        def model_has_property?(model_name, property)
          spec = get_model_spec(model_name)
          spec.key?(property.to_s)
        end
        
        def get_model_property(model_name, property)
          spec = get_model_spec(model_name)
          spec[property.to_s]
        end

        # Canonicalized accessors (prefer these over raw get_model_property going forward)
        def tool_capability?(model_name)
          get_model_property(model_name, "tool_capability") != false
        end

        def supports_streaming?(model_name)
          prop = get_model_property(model_name, "supports_streaming")
          prop.nil? ? true : !!prop
        end

        # True when the STT model writes the text while the user speaks.
        # Drives the client-side gate that picks the AudioWorklet PCM capture
        # path over the batch MediaRecorder path.
        def supports_realtime_streaming?(model_name)
          get_model_property(model_name, "supports_realtime_streaming") == true
        end

        # The model a recording or a file is sent to when a model that only
        # streams is chosen (stt_file_model); the model itself otherwise.
        def stt_file_model(model_name)
          named = get_model_property(model_name, "stt_file_model")
          named.is_a?(String) && !named.empty? ? named : model_name
        end

        # True when the STT model transcribes client-committed audio in a
        # realtime transcription session with turn detection off (one item
        # per commit). The timed transcript of video and audio sends speech
        # segments this way.
        def supports_segment_transcription?(model_name)
          get_model_property(model_name, "supports_segment_transcription") == true
        end

        # What an OpenAI transcription request says of the expected language:
        # a list for a model that takes one (stt_language_list), the single
        # field for the others, nothing when it is left to the model. A form
        # names a list `languages[]`.
        def stt_language_param(model_name, lang_code, form: false)
          code = lang_code.to_s.strip
          return {} if code.empty? || code == "auto"
          return { language: code } unless get_model_property(model_name, "stt_language_list") == true

          { (form ? :"languages[]" : :languages) => [code] }
        end

        # Follow a deprecated model to the successor the catalog names for it,
        # so a value saved before the model was retired still resolves to
        # something that answers. Returns the model unchanged when it is not
        # deprecated or names no successor; follows a chain of successors, and
        # stops rather than loop if the catalog ever points one at itself.
        #
        # The frontend migrates its own saved selections when it loads, but
        # values also reach the server without passing through that code (a
        # session parameter read by another component, a client that skips the
        # dropdown), so the resolution belongs here too.
        def resolve_deprecated_model(model_name)
          seen = []
          current = model_name.to_s
          while get_model_property(current, "deprecated") == true
            successor = get_model_property(current, "successor")
            break unless successor.is_a?(String) && !successor.empty?
            break if seen.include?(successor)

            seen << current
            current = successor
          end
          current
        end

        # Which provider API transcribes this STT model, from the
        # `stt_provider` declaration in model_spec.js (which documents why the
        # model name is not a usable substitute). Falls back to the name, then
        # to "openai".
        def stt_provider(model_name)
          declared = get_model_property(model_name, "stt_provider")
          return declared.to_s if declared.is_a?(String) && !declared.empty?

          stt_provider_from_name(model_name)
        end

        # Fallback for a model with no declaration: a user-defined entry in
        # ~/monadic/config/models.json, or a provider variant selected before
        # its catalog entry lands. Locked to the frontend gate's copy by
        # test/frontend/stt-gate-prefix-parity.test.js.
        def stt_provider_from_name(model_name)
          model = model_name.to_s
          return "gemini" if model.start_with?("gemini-")
          return "elevenlabs" if model.start_with?("scribe")
          return "cohere" if model.start_with?("cohere-transcribe")
          return "mistral" if model.start_with?("voxtral")
          return "xai" if model.start_with?("xai-stt")
          return "meta" if model.start_with?("muse-voice-transcribe")

          "openai"
        end

        # True when the model runs a full speech-to-speech (STS) session over
        # a provider realtime API (OpenAI Realtime / xAI Realtime). Gates the
        # STS path so realtime-only models are never routed through the
        # ordinary text-chat pipeline. The model list is the SSOT
        # (model_spec.js entries carrying supports_speech_to_speech).
        def supports_speech_to_speech?(model_name)
          get_model_property(model_name, "supports_speech_to_speech") == true
        end

        def vision_capability?(model_name)
          prop = get_model_property(model_name, "vision_capability")
          prop.nil? ? true : !!prop
        end

        def supports_pdf?(model_name)
          !!get_model_property(model_name, "supports_pdf")
        end

        def supports_pdf_upload?(model_name)
          !!get_model_property(model_name, "supports_pdf_upload")
        end

        def supports_web_search?(model_name)
          get_model_property(model_name, "supports_web_search") == true
        end

        # True when the spec advertises a user-adjustable "temperature" range
        # ([[min, max], default]). This key is the SSOT for sampling control:
        # the Web UI enables its temperature slider on exactly this key, and
        # helpers must NOT send a temperature for models without it. No Gemini
        # entry carries the key — the Gemini 3 Developer Guide mandates the
        # default temperature (1.0); lower values risk looping / degraded
        # output — so MDSL- or caller-supplied temperatures are dropped there.
        def supports_temperature?(model_name)
          !get_model_property(model_name, "temperature").nil?
        rescue StandardError
          false
        end
        
        def supports_verbosity?(model_name)
          # Support both old format (supports_verbosity: true) and new format (verbosity: [[options], default])
          return true if get_model_property(model_name, "supports_verbosity") == true
          verbosity = get_model_property(model_name, "verbosity")
          verbosity.is_a?(Array) && verbosity.length == 2
        end

        def get_verbosity_options(model_name)
          verbosity = get_model_property(model_name, "verbosity")
          return nil unless verbosity.is_a?(Array) && verbosity.length == 2

          options = verbosity[0]
          default = verbosity[1]

          { options: options, default: default }
        end
        
        def skip_in_progress_events?(model_name)
          get_model_property(model_name, "skip_in_progress_events") == true
        end

        def is_agent_model?(model_name)
          get_model_property(model_name, "is_agent_model") == true
        end

        def agent_type(model_name)
          get_model_property(model_name, "agent_type")
        end

        def adaptive_reasoning?(model_name)
          get_model_property(model_name, "adaptive_reasoning") == true
        end
        
        def get_reasoning_effort_options(model_name)
          reasoning_effort = get_model_property(model_name, "reasoning_effort")
          return nil unless reasoning_effort.is_a?(Array) && reasoning_effort.length == 2
          
          options = reasoning_effort[0]
          default = reasoning_effort[1]
          
          { options: options, default: default }
        end
        
        # The least reasoning a model can be asked for: "none" where the model
        # accepts it, otherwise its lowest level. nil when the catalog gives
        # the model no [options, default] effort pair. For short helper calls
        # (context extraction, image description) that must not spend their
        # token budget on reasoning, whatever the model does by default.
        def lowest_reasoning_effort(model_name)
          options = get_reasoning_effort_options(model_name)&.dig(:options)
          return nil unless options.is_a?(Array) && !options.empty?

          options.include?("none") ? "none" : options.first
        end

        def supports_reasoning_effort_minimal?(model_name)
          effort_config = get_reasoning_effort_options(model_name)
          return false unless effort_config
          
          effort_config[:options].include?("minimal")
        end
        
        def supports_thinking?(model_name)
          get_model_property(model_name, "supports_thinking") == true
        end

        def supports_adaptive_thinking?(model_name)
          get_model_property(model_name, "supports_adaptive_thinking") == true
        end

        # True when the provider's API returns 400 on any temperature/top_p/top_k
        # value. Callers must omit sampling params entirely for these models.
        # Currently applies to Claude Opus 4.7+.
        def rejects_sampling_params?(model_name)
          get_model_property(model_name, "rejects_sampling_params") == true
        end

        # True when the provider's default is to return an empty thinking block.
        # Callers who want visible reasoning must explicitly request display.
        # Currently applies to Claude Opus 4.7+.
        def thinking_display_default_omitted?(model_name)
          get_model_property(model_name, "thinking_display_default_omitted") == true
        end

        # True when the model returns 400 on a forced tool_choice ("any" or
        # "tool"). Claude Fable 5.1 introduced this; the helper sends "auto"
        # instead and relies on the prompt to steer tool use.
        def rejects_forced_tool_choice?(model_name)
          get_model_property(model_name, "rejects_forced_tool_choice") == true
        end

        # True when the model binds each thinking block to the exact request
        # prefix that produced it and rejects a replay after that prefix
        # changed (Claude Fable 5.1). The helper opts such models into
        # "drop_block" under the thinking-binding-controls beta so a changed
        # prefix degrades to a dropped block instead of a 400.
        def thinking_block_binding?(model_name)
          get_model_property(model_name, "thinking_block_binding") == true
        end

        # True when the API runs adaptive thinking if the request omits
        # `thinking` (Claude Opus 5 / 5.5, Sonnet 5 / 5.5, Fable 5 / 5.1),
        # unlike Opus 4.8 / 4.7, where omitting it means no thinking. On these
        # models reasoning effort "none" cannot be expressed by leaving thinking
        # out, so claude_helper sends the lowest effort instead.
        def thinking_on_by_default?(model_name)
          get_model_property(model_name, "thinking_on_by_default") == true
        end

        def supports_thinking_level?(model_name)
          get_model_property(model_name, "supports_thinking_level") == true
        end

        def get_thinking_level_options(model_name)
          levels = get_model_property(model_name, "thinking_level")
          return nil unless levels.is_a?(Array) && levels.length == 2
          options = levels[0]
          default = levels[1]
          { options: options, default: default }
        end

        def supports_context_management?(model_name)
          get_model_property(model_name, "supports_context_management") == true
        end

        def responses_api?(model_name)
          get_model_property(model_name, "api_type") == "responses"
        end
        
        def supports_parallel_function_calling?(model_name)
          get_model_property(model_name, "supports_parallel_function_calling") == true
        end
        
        def get_thinking_constraints(model_name)
          get_model_property(model_name, "thinking_constraints")
        end

        def supports_structured_outputs?(model_name)
          get_model_property(model_name, "structured_output") == true
        end

        def get_structured_output_mode(model_name)
          get_model_property(model_name, "structured_output_mode")
        end

        def get_structured_output_beta(model_name)
          get_model_property(model_name, "structured_output_beta")
        end

        def get_thinking_budget(model_name)
          get_model_property(model_name, "thinking_budget")
        end
        
        def supports_reasoning_content?(model_name)
          get_model_property(model_name, "supports_reasoning_content") == true
        end
        
        def is_reasoning_model?(model_name)
          get_model_property(model_name, "is_reasoning_model") == true
        end

        def supports_file_inputs?(model_name)
          !!get_model_property(model_name, "supports_file_inputs")
        end

        # --- TTS accessors ---

        # Canonical TTS family key (openai-instruction / openai / xai /
        # gemini / elevenlabs-v3 / elevenlabs / mistral). Nil when the model
        # has no TTS metadata.
        def tts_family(model_name)
          get_model_property(model_name, "tts_family")
        end

        # True when a Gemini TTS model takes a spoken-pace instruction at the
        # start of the text; the others get none.
        def tts_pace_prefix?(model_name)
          get_model_property(model_name, "tts_pace_prefix") == true
        end

        # In-band style directive syntax; nil keeps the legacy prefix.
        def tts_style_directive(model_name)
          get_model_property(model_name, "tts_style_directive")
        end

        # Supported voice list for the TTS model, or nil when unknown.
        def tts_voices(model_name)
          get_model_property(model_name, "tts_voices")
        end

        # Preferred default voice for the TTS model, or nil when unknown.
        def tts_default_voice(model_name)
          get_model_property(model_name, "tts_default_voice")
        end

        def deprecated?(model_name)
          get_model_property(model_name, "deprecated") == true
        end

        def ui_hidden?(model_name)
          get_model_property(model_name, "ui_hidden") == true
        end

        # --- Provider Defaults accessors ---

        # Load and cache the providerDefaults object from model_spec.js
        def load_provider_defaults
          return @provider_defaults if @provider_defaults

          js_content = read_model_spec_js
          @provider_defaults = js_content ? extract_js_object(js_content, "providerDefaults") : {}
        rescue => e
          puts "Warning: Failed to load providerDefaults: #{e.message}"
          @provider_defaults = {}
        end

        # --- Image generation parameter vocabularies ---

        # What a provider's image generation accepts for one parameter, e.g.
        # image_options("openai", "size"). MDSL tool definitions call this
        # instead of listing the values themselves: a copied enum drifts when
        # the provider's models change and the model then picks a value the API
        # rejects (the OpenAI tool offered DALL-E sizes for months after DALL-E
        # was removed). Returns [] when unknown, so a caller that guards on
        # empty keeps working if the vocabulary is missing.
        # `model:` resolves a parameter whose accepted values differ per model
        # (OpenAI's quality is listed so). Omitting `model:` resolves for the provider's
        # default image model, so an existing caller keeps the behaviour it had.
        #
        # Three cases are kept distinct, because collapsing them is how a caller
        # ends up sending a value the API rejects:
        #   - the model defines the parameter  -> its own list
        #   - the model omits the parameter    -> the provider-level list
        #   - the model is unknown here        -> [] (do not fall back)
        # The last one matters: guessing the default model's vocabulary for an
        # unrecognised model would let a new or mistyped model through to a
        # real request with a value nobody has checked against it.
        def image_options(provider, parameter, model: nil)
          opts = load_image_generation_options
          entry = opts[normalize_provider_key(provider)]
          return [] unless entry

          models = entry["models"]
          return Array(entry[parameter.to_s]) unless models.is_a?(Hash)

          name = model || get_provider_default(provider, "image")
          return [] if name.nil?

          # An unrecognised model resolves to nothing even if the provider
          # happens to define this parameter at its own level: the caller must
          # stop rather than send a default vocabulary to a model nobody has
          # checked. Returning the provider-level list here would make the
          # refusal depend on that list being absent, which is not a guarantee.
          per_model = models[name.to_s]
          return [] if per_model.nil?

          per_model.key?(parameter.to_s) ? Array(per_model[parameter.to_s]) : Array(entry[parameter.to_s])
        end

        # Every value any offered model accepts. Tool definitions need this:
        # an MDSL enum is resolved once when the app loads, while the model is
        # chosen per call, so neither the default model's list nor any single
        # model's list describes what may legitimately be asked for. The
        # combination is then checked against the chosen model before the
        # request goes out — see image_option_supported?.
        def image_tool_options(provider, parameter)
          opts = load_image_generation_options
          entry = opts[normalize_provider_key(provider)]
          return [] unless entry

          models = entry["models"]
          return Array(entry[parameter.to_s]) unless models.is_a?(Hash)

          offered = Array(load_provider_defaults.dig(normalize_provider_key(provider), "image"))
          offered = models.keys if offered.empty?

          offered.flat_map { |m| image_options(provider, parameter, model: m) }.uniq
        end

        # Whether one model accepts one value. Returns false for an unknown
        # model rather than true, so the caller stops instead of paying for a
        # request the API will reject.
        def image_option_supported?(provider, parameter, value, model:)
          allowed = image_options(provider, parameter, model: model)
          return false if allowed.empty?

          allowed.include?(value.to_s)
        end

        # The TTS provider selector's values (ttsChoices in model_spec.js);
        # resolved through Monadic::Utils::TtsProvider.
        def load_tts_choices
          return @tts_choices if @tts_choices

          js_content = read_model_spec_js
          @tts_choices = js_content ? extract_js_object(js_content, "ttsChoices") : {}
        rescue StandardError => e
          puts "Warning: Failed to load ttsChoices: #{e.message}"
          @tts_choices = {}
        end

        # The providers offered nowhere (unsupportedProviders in
        # model_spec.js), as providerDefaults keys.
        def unsupported_providers
          return @unsupported_providers if @unsupported_providers

          js_content = read_model_spec_js
          table = js_content ? extract_js_object(js_content, "unsupportedProviders") : {}
          @unsupported_providers = table.select { |_, on| on == true }.keys.freeze
        rescue StandardError => e
          puts "Warning: Failed to load unsupportedProviders: #{e.message}"
          @unsupported_providers = [].freeze
        end

        # Whether a provider (any name normalize_provider_key takes) is offered.
        def provider_offered?(provider)
          !unsupported_providers.include?(normalize_provider_key(provider))
        end

        # The tools a provider's model is not offered (withheldTools in
        # model_spec.js): the provider's entries but those that except the
        # model.
        def withheld_tools(provider, model)
          entries = withheld_tools_table[normalize_provider_key(provider)]
          return [] unless entries.is_a?(Hash)

          entries.reject { |_, rule| rule.is_a?(Hash) && Array(rule["except"]).include?(model.to_s) }.keys
        end

        def withheld_tools_table
          return @withheld_tools_table if @withheld_tools_table

          js_content = read_model_spec_js
          @withheld_tools_table = (js_content ? extract_js_object(js_content, "withheldTools") : {}).freeze
        rescue StandardError => e
          puts "Warning: Failed to load withheldTools: #{e.message}"
          @withheld_tools_table = {}.freeze
        end

        def load_image_generation_options
          return @image_generation_options if @image_generation_options

          js_content = read_model_spec_js
          @image_generation_options =
            js_content ? extract_js_object(js_content, "imageGenerationOptions") : {}
        rescue StandardError => e
          puts "Warning: Failed to load imageGenerationOptions: #{e.message}"
          @image_generation_options = {}
        end

        # Every model a provider offers for a category, in the order the catalog
        # lists them (the first is the default). Callers that must reject an
        # unrecognised model need the whole list, not just the default.
        def provider_default_models(provider, category = "chat")
          Array(get_provider_models(provider, category))
        end

        # Get the default model (first in list) for a provider and category
        def get_provider_default(provider, category = "chat")
          models = get_provider_models(provider, category)
          models&.first
        end

        # Get the full model list for a provider and category
        def get_provider_models(provider, category = "chat")
          defaults = load_provider_defaults
          key = normalize_provider_key(provider)
          provider_entry = defaults[key]
          return nil unless provider_entry

          provider_entry[category.to_s]
        end

        # Convenience accessors
        def default_chat_model(provider)
          get_provider_default(provider, "chat")
        end

        def default_code_model(provider)
          get_provider_default(provider, "code")
        end

        def default_vision_model(provider)
          get_provider_default(provider, "vision")
        end

        def default_audio_model(provider)
          get_provider_default(provider, "audio_transcription")
        end

        def default_image_model(provider)
          get_provider_default(provider, "image")
        end

        def default_video_model(provider)
          get_provider_default(provider, "video")
        end

        def default_music_model(provider)
          get_provider_default(provider, "music")
        end

        def default_tts_model(provider)
          get_provider_default(provider, "tts")
        end

        # Clears all caches; the next accessor call re-reads model_spec.js.
        # Must stay lazy: specs call this from `after` hooks where RSpec
        # stubs on read_model_spec_js are still active, so an eager
        # load_spec here would re-cache the stubbed (poisoned) content.
        def reload!
          @spec = nil
          @provider_defaults = nil
          @image_generation_options = nil
          @tts_choices = nil
          @unsupported_providers = nil
          @withheld_tools_table = nil
          remove_instance_variable(:@js_content) if defined?(@js_content)
          nil
        end

        private

        # Read and cache the model_spec.js file content (shared between load_spec and load_provider_defaults)
        def read_model_spec_js
          return @js_content if defined?(@js_content)

          spec_path = File.join(
            File.dirname(__FILE__),
            "..", "..", "..",
            "public", "js", "monadic", "model_spec.js"
          )
          @js_content = File.exist?(spec_path) ? File.read(spec_path) : nil
        end

        # Extract a JavaScript object assigned to `const <var_name> = { ... }` using brace matching.
        # Returns a Ruby Hash, or {} if not found.
        def extract_js_object(js_content, var_name)
          pattern = /const\s+#{Regexp.escape(var_name)}\s*=\s*\{/
          return {} unless js_content =~ pattern

          start_pos = js_content.index(pattern)
          start_pos = js_content.index("{", start_pos)

          brace_count = 0
          end_pos = nil

          js_content[start_pos..-1].each_char.with_index do |char, i|
            if char == '{'
              brace_count += 1
            elsif char == '}'
              brace_count -= 1
              if brace_count == 0
                end_pos = start_pos + i
                break
              end
            end
          end

          return {} unless end_pos

          json_string = js_content[start_pos..end_pos]
          # Clean up JavaScript syntax to make it valid JSON
          json_string = json_string.gsub(%r{//.*$}, "")
          json_string = json_string.gsub(%r{/\*.*?\*/}m, "")
          json_string = json_string.gsub(/,(\s*[}\]])/, '\1')

          JSON.parse(json_string)
        rescue JSON::ParserError
          {}
        end

        # Normalize provider key aliases to canonical keys used in providerDefaults
        def normalize_provider_key(provider)
          key = provider.to_s.strip.downcase
          case key
          when "google"    then "gemini"
          when "claude"    then "anthropic"
          when "grok"      then "xai"
          else key
          end
        end

        # Normalize alias properties into canonical names without removing the originals.
        # This helps keep a single vocabulary across providers while staying backward compatible.
        def normalize_spec(spec)
          return spec unless spec.is_a?(Hash)

          spec.each do |model, props|
            next unless props.is_a?(Hash)

            # reasoning_model -> is_reasoning_model
            if props.key?("reasoning_model") && !props.key?("is_reasoning_model")
              props["is_reasoning_model"] = !!props["reasoning_model"]
            end

            # websearch_capability / websearch -> supports_web_search
            if !props.key?("supports_web_search")
              if props.key?("websearch_capability")
                props["supports_web_search"] = !!props["websearch_capability"]
              elsif props.key?("websearch")
                props["supports_web_search"] = !!props["websearch"]
              end
            end

            # is_slow_model -> latency_tier: "slow"
            if props["is_slow_model"] == true && !props.key?("latency_tier")
              props["latency_tier"] = "slow"
            end

            # responses_api (bool) -> api_type: "responses"
            if props["responses_api"] == true && !props.key?("api_type")
              props["api_type"] = "responses"
            end

            # supports_structured_output -> structured_output
            #
            # Two spellings are in the catalog: OpenAI, Cohere and Mistral
            # entries use the `supports_` form, Anthropic and xAI the bare one.
            # `supports_structured_outputs?` reads the bare name, so without
            # this it answers false for every model in the first group — and
            # answers it silently, since a missing property is indistinguishable
            # from a declared false.
            if props.key?("supports_structured_output") && !props.key?("structured_output")
              props["structured_output"] = !!props["supports_structured_output"]
            end

            # For UI clarity: if supports_pdf is true but supports_pdf_upload is explicitly false for some providers,
            # keep as-is. Do not auto-populate supports_pdf_upload to avoid changing behavior.
          end

          spec
        end
      end
    end
  end
end
