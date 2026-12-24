# frozen_string_literal: true

require_relative 'utils/privacy/taint'

module Monadic
  # The ways a chat's turns work on what is on the work screen. Every app
  # says which its chats have: those the user can choose from (its
  # `behaviors` feature), the one it always works by (`behavior`), or, with
  # neither, none. A choice is one of the message's settings (TurnSettings):
  # the same for the whole answer, so a change takes effect with the next
  # message. A behavior brings its instructions and the tools they name
  # together: both follow from the one value read here. The behaviors
  # work on the same thing, a document on the work screen, and differ in
  # how a turn changes it.
  module Behaviors
    # A draft, written again whole as it is revised.
    ITERATION = "iteration"
    # A text that grows, a part added at a time.
    ACCUMULATION = "accumulation"
    # A goal the user works toward and the AI leads to, with where the
    # work stands kept current.
    FACILITATION = "facilitation"

    KNOWN = [ITERATION, ACCUMULATION, FACILITATION].freeze

    # The tool group a behavior's instructions call.
    TOOL_GROUPS = { ITERATION => :documents, ACCUMULATION => :documents, FACILITATION => :documents }.freeze

    module_function

    # value as a behavior's name, or nil.
    def named(value)
      KNOWN.include?(value.to_s) ? value.to_s : nil
    end

    # The behaviors the user can choose from in the app (an APPS key).
    def offered(app_name)
      Array(setting(app_name, :behaviors)).filter_map { |name| named(name) }
    end

    # The behavior the app always works by, or nil.
    def fixed(app_name)
      named(setting(app_name, :behavior))
    end

    # The behavior a message that names one (or nil) works by in the app:
    # the app's own where it always works by one, and otherwise the one
    # named when the app offers it.
    def settled(app_name, name)
      fixed(app_name) || offered(app_name).find { |offered_name| offered_name == name.to_s }
    end

    # The behavior the message being answered in session's chat is
    # answered with: the one settled as the message was accepted, whatever
    # app the chat has by then, and outside an answer the one its kept
    # parameters say; none in a chat without a work screen (a chat that
    # hides words has none, and is answered in the chat alone).
    def chosen(session)
      params = session.respond_to?(:[]) ? session[:parameters] : nil
      return nil unless params.respond_to?(:[])

      require_relative 'workspace/request_context'
      message = Monadic::Workspace::RequestContext.current&.settings_for(params)
      name = message ? message.behavior : settled(params["app_name"] || params[:app_name], params["behavior"])
      return nil unless name && Monadic::Utils::Privacy::Taint.allows?(session, :work_screen)

      name
    end

    # The tools of the app's behaviors that the one the message is answered
    # with does not call: not offered to it, and not run for it.
    def closed_tool_names(session, app = nil)
      params = session.respond_to?(:[]) ? session[:parameters] : nil
      app ||= (params["app_name"] || params[:app_name]) if params.respond_to?(:[])
      groups = [*offered(app), *fixed(app)].map { |name| TOOL_GROUPS.fetch(name) }.uniq - [TOOL_GROUPS[chosen(session)]]
      return Set.new if groups.empty?

      require_relative 'shared_tools/registry'
      groups.each_with_object(Set.new) do |group, names|
        MonadicSharedTools::Registry::TOOL_GROUPS.fetch(group)[:tools].each { |tool| names << tool[:name].to_s }
      end
    end

    def setting(app_name, key)
      app = (APPS[app_name.to_s] if defined?(APPS) && app_name)
      settings = app.respond_to?(:settings) ? app.settings : nil
      settings[key] || settings[key.to_s] if settings.respond_to?(:[])
    end
    private_class_method :setting
  end
end
