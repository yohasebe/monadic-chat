# frozen_string_literal: true

require "digest"
require "json"
require_relative "dsl/provider_config"
require_relative "dsl/built_in_apps"
require_relative "second_opinion/targets"
require_relative "own_instructions"
require_relative "utils/app_names"
require_relative "chat_app"

module Monadic
  # What a chat taken back (from the history, a file, the tab's saved copy)
  # was with, and the app it goes on in. An app that is there keeps its
  # chats. The chat of one that is gone goes on in the Chat of the same
  # provider; where its provider is not known, or something in it is of
  # another one, it is only shown.
  module ChatOrigin
    # The provider at the end of an app's name.
    PROVIDER_IN_NAME = /(OpenAI|Claude|Anthropic|Gemini|Google|Cohere|Mistral(?:AI)?|DeepSeek|Grok|xAI|Meta|Ollama|Perplexity)\z/i

    # In the session: what the chat was with ({ "app", "group", "provider",
    # "continued" }), kept with it and never given to or taken from the page.
    KEY = :origin
    FIELDS = %w[app group provider].freeze
    # Where a chat from before its provider was kept has that of its app now.
    INFERRED = "inferred"
    # In the session: whether the chat can go on (true, false), or :unsettled
    # where that could not be settled. Never saved.
    VERDICT = :_chat_goes_on
    # In the session: what the history keeps of a chat that was opened in
    # another app than its own, or only shown (a digest). It is saved once
    # that changes.
    SHOWN_WITH = :origin_shown_with

    module_function

    # Settles what becomes of the chat just put in the session, whose
    # settings and messages name its apps as they were kept. from: :tab for
    # what the tab itself saved. The session is changed whole or not at all.
    # Returns :own, :moved or :shown.
    def settle!(session, from:)
      session[VERDICT] = :unsettled
      params = (session[:parameters] || {}).dup
      messages = Array(session[:messages]).map { |m| m.is_a?(Hash) ? m.dup : m }
      said = messages.select { |message| said?(message) }
      origin = clean(session[KEY]) || (from == :tab ? kept(session) : of_kept(params, messages))
      last = [origin["app"], *origin["continued"]].last.to_s
      named = params["app_name"].to_s
      now = goes_on_in(last, record: origin, said: said.map { |m| m["app_name"] }) if named.empty? || same?(named, last)
      moved = !now.nil? && now != Utils::AppNames.merged(last)
      if now
        origin["provider"] ||= own(now)
        origin["continued"] = [*origin["continued"], now] if moved
        go_on!(params, messages, now, last, moved)
      else
        name_all!(messages, last)
      end
      session[KEY] = origin unless said.empty?
      (session[:parameters] ||= {}).replace(params)
      (session[:messages] ||= []).replace(messages)
      session[VERDICT] = !now.nil? || said.empty?
      return :moved if moved

      session[VERDICT] ? :own : :shown
    end

    # Whether what was said in the session's chat can be answered. A chat
    # nobody settled cannot.
    def goes_on?(session)
      session[VERDICT] == true || Array(session[:messages]).none? { |message| said?(message) }
    end

    # The chat was put in from the history, which has it as it was.
    def opened!(session)
      session[SHOWN_WITH] = content_of(session, History::Serializer.payload(session))
    end

    def unsettled?(session)
      session[VERDICT] == :unsettled
    end

    # Whether the session's chat, of which the history keeps payload, is as
    # it was opened. Once changed it is saved as any other.
    def as_opened?(session, payload)
      return false unless session.key?(SHOWN_WITH)
      return true if session[SHOWN_WITH] == content_of(session, payload)

      session.delete(SHOWN_WITH)
      false
    end

    # What was said and hidden in the chat, as the history keeps it.
    def content_of(session, payload)
      words = History.word_table_now(session[Workspace::Chats::SESSION_KEY])
      Digest::SHA256.hexdigest(JSON.generate([(payload || {}).slice("messages", "word_table", "monadic_state"), words]))
    end

    # What is kept with the session's chat: its origin, or for one that
    # began here the app it is with.
    def kept(session)
      clean(session[KEY]) || begin
        name = Utils::AppNames.merged(ChatApp.of(session))
        settings = there?(name) ? apps[name].settings : {}
        { "app" => name, "group" => settings["group"] || settings[:group], "provider" => own(name) }.compact
      end
    end

    # A record in its checked form, or nil.
    def clean(record)
      return nil unless record.is_a?(Hash) && record["app"].is_a?(String) && !record["app"].empty?

      out = record.slice(*FIELDS).select { |_, value| value.is_a?(String) }
      continued = Array(record["continued"]).grep(String)
      out["continued"] = continued unless continued.empty?
      out[INFERRED] = true if record[INFERRED] == true
      out
    end

    # The origin of a file's chat: its record, with what its settings say of
    # the provider where the record does not.
    def of_file(record, params, messages)
      kept = of_kept(params, messages)
      found = clean(record) or return kept
      found.delete("provider") if found["provider"].to_s.empty?
      return found if found["provider"]

      found.delete("group") unless MonadicDSL::ProviderConfig.key_for(found["group"])
      kept.slice("group", "provider").merge(found)
    end

    # The origin of a chat kept without one: what its settings say.
    def of_kept(params, messages)
      name = params["app_name"].to_s
      name = messages.reverse.filter_map { |m| m["app_name"] }.find { |said| !said.to_s.empty? }.to_s if name.empty?
      found = { "app" => name, "group" => params["group"], "provider" => params["provider"] }.select { |_, value| value.is_a?(String) }
      recorded(found) ? found : found.merge(INFERRED => true)
    end

    # The chat goes on in the app now: all its messages are of it, under
    # the name each was said in.
    def go_on!(params, messages, now, last, moved)
      name_all!(messages, last)
      messages.each do |message|
        message["app_name"] = Utils::AppNames.merged(message["app_name"])
        message[ChatApp::CONTINUED] = now unless message["app_name"] == now
      end
      params["app_name"] = now
      settings_of!(params, messages, now) if moved
    end

    # The settings and the prompt of the app the chat goes on in, in place of
    # those of the one that is gone. Later system messages are the chat's own.
    def settings_of!(params, messages, now)
      %w[display_name icon description tools group provider models behavior].each { |key| params.delete(key) }
      offered = apps[now].settings
      models = Array(offered["models"] || offered[:models])
      params["model"] = offered["model"] || offered[:model] unless models.empty? || models.include?(params["model"])
      prompt = params["initial_prompt"] = Utils::AppNames.prompt_of(now).to_s
      first = messages.first
      if first.is_a?(Hash) && first["role"] == "system"
        %w[tokens original_text].each { |key| first.delete(key) }
        first.merge!("text" => prompt, "html" => prompt, "app_name" => now)
      else
        OwnInstructions.base!({ parameters: params, messages: messages }, now)
      end
    end

    # Every message has the name of an app; no mark but of this settling.
    def name_all!(messages, name)
      messages.each do |message|
        message.delete(ChatApp::CONTINUED)
        message["app_name"] = name if message["app_name"].to_s.empty?
      end
    end

    def said?(message)
      message.is_a?(Hash) && %w[user assistant].include?(message["role"])
    end

    # The app the chat goes on in, by its name now, or nil when it is only
    # shown. name: the app it was in last, as it was kept; record: what was
    # kept with it (its first app, provider, group; {} without); said: the
    # apps its settings and messages name. All of them are of one provider,
    # or the chat does not go on.
    def goes_on_in(name, record: {}, said: [])
      name = name.to_s
      first = (record["app"] || name).to_s
      provider = first_provider(first, record)
      return nil if provider == :unclear

      others = [name, *record["continued"], *said].map { |other| Utils::AppNames.merged(other.to_s) }.uniq
      others -= ["", first, Utils::AppNames.merged(first)]
      return nil unless others.all? { |other| provider && provider_of(other) == provider }

      now = Utils::AppNames.merged(name)
      return now if there?(now) && (provider.nil? || provider == own(now))

      provider && chat_of(provider)
    end

    # The provider of the chat's first app: the one kept with it, or that of
    # the app there is, of its group or of its name. :unclear where they
    # tell two, or one that is not offered here.
    def first_provider(name, record)
      kept = MonadicDSL::ProviderConfig.key_for(record["provider"])
      return kept if kept
      return :unclear unless record["provider"].to_s.empty?

      now = Utils::AppNames.merged(name)
      # A removed app was of the provider it is known to have been of.
      here = if Utils::AppNames::REMOVED.key?(name) then provider_of(name) || (return :unclear)
             elsif there?(now) then own(now)
             end
      group = MonadicDSL::ProviderConfig.key_for(record["group"])
      return :unclear if here && group && here != group

      here || group || provider_of(name)
    end

    # The provider kept with the chat: its key, or nil where none is kept
    # or its name is not that of a provider (a group can have any name).
    def recorded(record)
      %w[provider group].each do |field|
        key = MonadicDSL::ProviderConfig.key_for(record[field])
        return key if key
      end
      nil
    end

    # The provider of an app by its name: a removed one's, that of the app
    # there is now, or the one at the end of the name. nil where none tells,
    # or where an app of another provider has the name of a removed one.
    def provider_of(name)
      name = name.to_s
      if (chat = Utils::AppNames::REMOVED[name])
        known = Utils::AppNames::FORMER_PROVIDERS[name] || at_end_of(chat)
        return there?(name) && own(name) != known ? nil : known
      end

      now = Utils::AppNames.merged(name)
      there?(now) ? own(now) : at_end_of(name)
    end

    def at_end_of(name)
      label = name[PROVIDER_IN_NAME]
      label && (MonadicDSL::ProviderConfig.key_for(label) || label.downcase)
    end

    # The Chat of a provider that comes with Monadic Chat, or nil.
    def chat_of(provider)
      apps.keys.find { |name| name.match?(/\AChat[A-Z]/) && MonadicDSL::BuiltInApps.include?(name) && own(name) == provider }
    end

    def own(name)
      SecondOpinion::Targets.own(name)
    end

    def same?(one, other)
      Utils::AppNames.merged(one) == Utils::AppNames.merged(other)
    end

    def there?(name)
      apps.key?(name)
    end

    def apps
      defined?(::APPS) ? ::APPS : {}
    end
    private_class_method :own, :at_end_of, :same?, :there?, :apps, :said?, :name_all!, :settings_of!, :go_on!, :content_of, :first_provider
  end
end
