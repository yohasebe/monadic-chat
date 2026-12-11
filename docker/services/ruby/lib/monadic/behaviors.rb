# frozen_string_literal: true

require_relative 'turn_settings'
require_relative 'utils/privacy/taint'

module Monadic
  # The ways a chat's turns work on what is on the work screen, which the
  # user chooses for a message in an app that offers them (its `behaviors`
  # feature). The choice is one of the message's settings (TurnSettings):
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

    # How a behavior uses the work screen
    # (SystemPromptInjector::WORK_SCREEN_PROMPTS).
    WORK_SCREEN_MODES = { ITERATION => "drafts", ACCUMULATION => "parts", FACILITATION => "goal" }.freeze

    module_function

    # value as a behavior's name, or nil.
    def named(value)
      KNOWN.include?(value.to_s) ? value.to_s : nil
    end

    # The behaviors the app (an APPS key) offers.
    def offered(app_name)
      app = (APPS[app_name.to_s] if defined?(APPS) && app_name)
      settings = app.respond_to?(:settings) ? app.settings : nil
      return [] unless settings.respond_to?(:[])

      Array(settings[:behaviors] || settings["behaviors"]).filter_map { |name| named(name) }
    end

    # The behavior the message being answered in session's chat is
    # answered with: the one it names, when the chat's app offers it and
    # the chat has a work screen (a chat that hides words has none, and is
    # answered in the chat alone).
    def chosen(session)
      params = session.respond_to?(:[]) ? session[:parameters] : nil
      return nil unless params.respond_to?(:[])

      name = Monadic::TurnSettings.current(params).behavior
      return nil unless name && offered(params["app_name"] || params[:app_name]).include?(name)
      return nil unless Monadic::Utils::Privacy::Taint.allows?(session, :work_screen)

      name
    end

    # The work screen mode of the chosen behavior, or nil.
    def work_screen_mode(session)
      WORK_SCREEN_MODES[chosen(session)]
    end

    # The tools of the behaviors app offers that the one the message
    # chooses does not call: not offered to it, and not run for it.
    def closed_tool_names(session, app = nil)
      params = session.respond_to?(:[]) ? session[:parameters] : nil
      app ||= (params["app_name"] || params[:app_name]) if params.respond_to?(:[])
      groups = offered(app).map { |name| TOOL_GROUPS.fetch(name) }.uniq - [TOOL_GROUPS[chosen(session)]]
      return Set.new if groups.empty?

      require_relative 'shared_tools/registry'
      groups.each_with_object(Set.new) do |group, names|
        MonadicSharedTools::Registry::TOOL_GROUPS.fetch(group)[:tools].each { |tool| names << tool[:name].to_s }
      end
    end
  end
end
