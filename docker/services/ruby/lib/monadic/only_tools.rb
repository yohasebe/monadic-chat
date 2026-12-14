# frozen_string_literal: true

require 'set'

module Monadic
  # An app's `only_tools` (MDSL feature): the tools its chats offer the
  # model, by name. Every other tool the app has, its own, those of the
  # app it is based on and those every app is given, is closed: not
  # offered, and not run (ProgressiveToolManager.closed_tool_names).
  module OnlyTools
    module_function

    # The names app (an APPS key) limits its tools to, or nil when it does
    # not limit them.
    def named(app_name)
      settings = settings_of(app_name)
      names = settings && (settings[:only_tools] || settings["only_tools"])
      names.nil? ? nil : Array(names).map(&:to_s)
    end

    # The names the app of session's chat limits its tools to, or nil.
    def for_session(session)
      named(app_of(session))
    end

    # The tools closed in the chat of session, in app (the session's app
    # when not given): those known by name. A request is also left with
    # the named tools alone as it is sent (BaseVendorHelper#offer_tools!,
    # a live conversation's tools), which takes out the others.
    def closed_tool_names(session, app = nil)
      app ||= app_of(session)
      only = named(app)
      return Set.new unless only

      known_tool_names(app) - only
    end

    def app_of(session)
      params = session.respond_to?(:[]) ? session[:parameters] : nil
      params.respond_to?(:[]) ? (params["app_name"] || params[:app_name]) : nil
    end

    # Every tool name app could offer: the shared tools, and the tools of
    # its definition.
    def known_tool_names(app_name)
      require_relative 'shared_tools/registry'
      require_relative 'utils/tool_dispatch_guard'
      names = Set.new
      MonadicSharedTools::Registry::TOOL_GROUPS.each_value { |group| group[:tools].each { |tool| names << tool[:name].to_s } }
      settings = settings_of(app_name)
      names.merge(Monadic::Utils::ToolDispatchGuard.offered_names(settings[:tools] || settings["tools"])) if settings
      names
    end

    def settings_of(app_name)
      app = (APPS[app_name.to_s] if defined?(APPS) && app_name)
      settings = app.respond_to?(:settings) ? app.settings : nil
      settings.respond_to?(:[]) ? settings : nil
    end
  end
end
