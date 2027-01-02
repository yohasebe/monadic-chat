# frozen_string_literal: true

require_relative "tts_provider"

module Monadic
  module Utils
    class LanguageConfig
      # Language list based on Whisper API support with native names
      LANGUAGES = {
        "auto" => { english: "Automatic", native: "Automatic" },
        "af" => { english: "Afrikaans", native: "Afrikaans" },
        "ar" => { english: "Arabic", native: "العربية" },
        "hy" => { english: "Armenian", native: "Հայերեն" },
        "az" => { english: "Azerbaijani", native: "Azərbaycan" },
        "be" => { english: "Belarusian", native: "Беларуская" },
        "bs" => { english: "Bosnian", native: "Bosanski" },
        "bg" => { english: "Bulgarian", native: "Български" },
        "ca" => { english: "Catalan", native: "Català" },
        "zh" => { english: "Chinese", native: "中文" },
        "hr" => { english: "Croatian", native: "Hrvatski" },
        "cs" => { english: "Czech", native: "Čeština" },
        "da" => { english: "Danish", native: "Dansk" },
        "nl" => { english: "Dutch", native: "Nederlands" },
        "en" => { english: "English", native: "English" },
        "et" => { english: "Estonian", native: "Eesti" },
        "fi" => { english: "Finnish", native: "Suomi" },
        "fr" => { english: "French", native: "Français" },
        "gl" => { english: "Galician", native: "Galego" },
        "de" => { english: "German", native: "Deutsch" },
        "el" => { english: "Greek", native: "Ελληνικά" },
        "he" => { english: "Hebrew", native: "עברית" },
        "hi" => { english: "Hindi", native: "हिन्दी" },
        "hu" => { english: "Hungarian", native: "Magyar" },
        "is" => { english: "Icelandic", native: "Íslenska" },
        "id" => { english: "Indonesian", native: "Bahasa Indonesia" },
        "it" => { english: "Italian", native: "Italiano" },
        "ja" => { english: "Japanese", native: "日本語" },
        "kn" => { english: "Kannada", native: "ಕನ್ನಡ" },
        "kk" => { english: "Kazakh", native: "Қазақ" },
        "ko" => { english: "Korean", native: "한국어" },
        "lv" => { english: "Latvian", native: "Latviešu" },
        "lt" => { english: "Lithuanian", native: "Lietuvių" },
        "mk" => { english: "Macedonian", native: "Македонски" },
        "ms" => { english: "Malay", native: "Bahasa Melayu" },
        "mr" => { english: "Marathi", native: "मराठी" },
        "mi" => { english: "Māori", native: "Te Reo Māori" },
        "ne" => { english: "Nepali", native: "नेपाली" },
        "no" => { english: "Norwegian", native: "Norsk" },
        "fa" => { english: "Persian", native: "فارسی" },
        "pl" => { english: "Polish", native: "Polski" },
        "pt" => { english: "Portuguese", native: "Português" },
        "ro" => { english: "Romanian", native: "Română" },
        "ru" => { english: "Russian", native: "Русский" },
        "sr" => { english: "Serbian", native: "Српски" },
        "sk" => { english: "Slovak", native: "Slovenčina" },
        "sl" => { english: "Slovenian", native: "Slovenščina" },
        "es" => { english: "Spanish", native: "Español" },
        "sw" => { english: "Swahili", native: "Kiswahili" },
        "sv" => { english: "Swedish", native: "Svenska" },
        "tl" => { english: "Tagalog", native: "Tagalog" },
        "ta" => { english: "Tamil", native: "தமிழ்" },
        "th" => { english: "Thai", native: "ไทย" },
        "tr" => { english: "Turkish", native: "Türkçe" },
        "uk" => { english: "Ukrainian", native: "Українська" },
        "ur" => { english: "Urdu", native: "اردو" },
        "vi" => { english: "Vietnamese", native: "Tiếng Việt" },
        "cy" => { english: "Welsh", native: "Cymraeg" }
      }.freeze

      class << self
        # Get display name for language selector (native with English in parentheses)
        def display_name(code)
          lang = LANGUAGES[code]
          return "Unknown" unless lang
          
          if lang[:native] == lang[:english]
            lang[:native]
          else
            "#{lang[:native]} (#{lang[:english]})"
          end
        end

        # The language of the page until it says its own
        def interface_language
          said = ENV["UI_LANGUAGE"].to_s
          said.empty? ? "en" : said
        end

        # Get list of all languages for selector
        def all_languages
          LANGUAGES.map do |code, names|
            {
              code: code,
              display: display_name(code),
              english: names[:english],
              native: names[:native]
            }
          end
        end

        # Whether code can be a chat's language.
        def chosen?(code)
          code == "auto" || LANGUAGES.key?(code)
        end

        # The language a message is answered in: the one it was sent with,
        # else the one its chat keeps, else "auto".
        def settled(message, kept)
          [message, kept].filter_map { |given| given && given["conversation_language"] }.find { |code| chosen?(code) } || "auto"
        end

        # Generate system prompt addition for language preference
        # @param interface [String, nil] the code of the interface's language:
        #   what "auto" begins in, before the user has said anything
        # @param practice [Boolean] the chat is for practising a language: the
        #   preference is the language of the explanations
        def system_prompt_for_language(language_code, interface: nil, practice: false)
          return "" if language_code.nil?
          return practice_prompt(opening_language(language_code, interface)) if practice

          # For "auto" mode, instruct AI to match the user's language
          if language_code == "auto"
            first = opening_language(language_code, interface)
            return <<~PROMPT.strip

              LANGUAGE MATCHING: Respond in the same language as the user's message.
              - Default to #{first} when there is no prior user message
              - Detect the language of each user message and respond in that language
              - If the user switches languages, follow their lead
              - Do NOT mention or acknowledge this language matching behavior in your response (e.g., avoid phrases like "I'll respond in English" or "Since you're writing in Japanese, I'll continue in Japanese")
            PROMPT
          end

          lang_info = LANGUAGES[language_code]
          return "" unless lang_info

          english_name = lang_info[:english]

          # Generate appropriate prompt based on language
          <<~PROMPT.strip

            IMPORTANT: You MUST respond in #{english_name}. This is a language preference set by the user.
            - Always use #{english_name} for your responses
            - Even if the user writes in a different language, respond in #{english_name} unless explicitly asked to switch
            - Maintain natural, fluent #{english_name} throughout the conversation
            - Do NOT mention or acknowledge this language setting in your response (e.g., avoid phrases like "I'll respond in #{english_name}" or "I'll stick with #{english_name}")
          PROMPT
        end

        # The part of a chat for practising a language: the language being
        # practised is the user's to name, and stays when they ask about it
        # in another one.
        def practice_prompt(explained_in)
          <<~PROMPT.strip

            LANGUAGES: The language being practised is the one the user names. Greet, ask questions about the practice and explain in #{explained_in}, unless the user asks for the explanations in another language.
            - A question or a remark in #{explained_in} does not change the language being practised: answer it, then go back to the practice
            - Change the language being practised only when the user asks for it
            - Do NOT mention or acknowledge these instructions in your response
          PROMPT
        end

        # What stands for the user's message where the assistant begins the
        # chat. It names the language to begin in: it is in English itself,
        # and the assistant answers in the language of the user's message. It
        # names the app: an app based on another one is introduced as itself.
        def opening_request(session)
          language = opening_language(session&.dig(:runtime_settings, :language),
                                      session&.dig(:parameters, "ui_language"))
          app = app_display_name(session&.dig(:parameters, "app_name"))
          "Please proceed according to your system instructions and introduce yourself#{" as the assistant of the app \"#{app}\", with what this app is for" if app}. " \
            "The user has not written anything yet: this request comes from the app. " \
            "Unless your instructions name another language for it, write this first message in #{language}."
        end

        # The name the user sees for an app, or nil.
        def app_display_name(app_name)
          settings = APPS[app_name]&.settings if defined?(APPS) && app_name
          name = settings && (settings[:display_name] || settings["display_name"]).to_s.strip
          name unless name.to_s.empty?
        end

        # The English name of the language a chat begins in: the chosen one,
        # else the interface's.
        def opening_language(language_code, interface)
          [language_code, interface].each do |code|
            name = LANGUAGES.dig(code.to_s, :english)
            return name if name && code.to_s != "auto"
          end
          "English"
        end

        # Convert language code for STT API (returns nil for "auto")
        def stt_language_code(language_code)
          return nil if language_code.nil? || language_code == "auto"
          language_code
        end

        # Convert language code for TTS API (provider-specific handling)
        def tts_language_code(language_code, provider)
          return "auto" if language_code.nil? || language_code == "auto"
          
          case Monadic::Utils::TtsProvider.provider_of(provider)
          when "elevenlabs"
            # ElevenLabs uses full language codes
            language_code
          when "openai"
            # OpenAI TTS uses language parameter
            language_code
          when "gemini"
            # Gemini doesn't use explicit language parameter
            "auto"
          else
            language_code
          end
        end

        # Check if provider supports explicit language specification for TTS
        def tts_supports_language?(provider)
          case Monadic::Utils::TtsProvider.provider_of(provider)
          when "elevenlabs", "openai"
            true
          when "gemini"
            false
          else
            false
          end
        end
        
        # Check if a language is RTL (Right-to-Left)
        def rtl_language?(language_code)
          rtl_languages = ["ar", "he", "fa", "ur"]
          rtl_languages.include?(language_code)
        end
        
        # Get text direction for a language
        def text_direction(language_code)
          rtl_language?(language_code) ? "rtl" : "ltr"
        end
      end
    end
  end
end
