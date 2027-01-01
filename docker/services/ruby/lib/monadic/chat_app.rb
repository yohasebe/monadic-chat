# frozen_string_literal: true

require_relative "utils/app_names"

module Monadic
  # The app a chat belongs to. A chat with messages keeps its app: another
  # one begins with a new chat, which the page asks for with RESET. What
  # names another app without it comes from a page that shows something
  # else than the session holds.
  module ChatApp
    # The app the chat of a message went on in.
    CONTINUED = "continued_in"
    # The provider at the end of an app's name.
    PROVIDER_IN_NAME = /(?:OpenAI|Claude|Anthropic|Gemini|Google|Cohere|Mistral(?:AI)?|DeepSeek|Grok|xAI|Meta|Ollama)\z/i

    module_function

    # What settings or a message from the page (incoming) mean for the
    # session's chat:
    #   :same      it goes on
    #   :new_chat  another app was chosen, and nothing was said yet
    #   :refused   the chat has messages and belongs to another app
    def change(session, incoming)
      named = name_in(incoming)
      current = of(session)
      return :same if named.empty? || current.empty? || named == current
      return :new_chat unless said?(session)

      # The page opens the chat of an app that is gone in another one of the
      # same provider.
      offered?(current) || other_provider?(current, named) ? :refused : :same
    end

    # The app of the session's chat: that of its settings, or of its last
    # message that names one; "" without any.
    def of(session)
      name = name_in(session[:parameters])
      name.empty? ? said_in(session) : name
    end

    # Gives the session's settings the name of its chat's app, where they
    # have none.
    def name!(session)
      name = of(session)
      (session[:parameters] ||= {})["app_name"] = name unless name.empty?
    end

    # The chat of an app that is gone goes on in the app named: its messages
    # so far are of that chat too, and keep the name they were written under.
    def continue!(session, named)
      current = of(session)
      named = named.to_s
      return if named.empty? || named == current || offered?(current)

      Array(session[:messages]).each do |message|
        message[CONTINUED] = named if [message["app_name"], message[CONTINUED]].include?(current)
      end
    end

    # A message for the session's chat, naming the chat's app.
    def message(session, incoming)
      name!(session)
      { "app_name" => of(session) }.merge(settings(incoming))
    end

    # incoming without what the page does not decide: an app without a
    # name, and the app's provider, which the app's definition gives.
    def settings(incoming)
      name = name_in(incoming)
      taken = incoming.except("group", "provider", "provider_gone")
      taken.delete("app_name") if name.empty?
      group = offered?(name) && defined?(::APPS) ? ::APPS[Utils::AppNames.current(name)]&.settings&.[]("group") : nil
      group ? taken.merge("group" => group) : taken
    end

    # Whether the live model (by its provider) is of the provider of the
    # session's app; also when the app's provider is not known.
    def live_provider?(session, live)
      own = SecondOpinion::Targets.own(of(session))
      own.nil? || own == MonadicDSL::ProviderConfig.new(live.to_s.delete_suffix("_live")).standard_key
    end

    # A reply being written counts: a chat can begin with the AI's.
    def said?(session)
      Array(session[:messages]).any? { |message| %w[user assistant].include?(message["role"]) } ||
        WebSocketHelper::Replies.pending_for?(session[Workspace::Chats::SESSION_KEY])
    end

    def offered?(name)
      return true unless defined?(::APPS) && ::APPS.respond_to?(:key?)

      ::APPS.key?(Utils::AppNames.current(name))
    end

    # Whether the app named is of another provider than the app that is gone,
    # as the name of that one tells it; false where it tells none.
    def other_provider?(gone, named)
      label = gone[PROVIDER_IN_NAME] or return false

      own = SecondOpinion::Targets.own(named)
      !own.nil? && own != MonadicDSL::ProviderConfig.new(label.downcase.sub("mistralai", "mistral")).standard_key
    end

    def name_in(params)
      params.respond_to?(:[]) ? params["app_name"].to_s : ""
    end

    def said_in(session)
      Array(session[:messages]).reverse_each { |message| return message["app_name"] unless message["app_name"].to_s.empty? }
      ""
    end
    private_class_method :other_provider?, :name_in, :said_in
  end
end
