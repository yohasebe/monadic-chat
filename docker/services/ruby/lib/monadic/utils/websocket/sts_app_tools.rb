# frozen_string_literal: true

require_relative "../../shared_tools/registry"
require_relative "../../workspace/request_context"
require_relative "../../workspace/chat_scope"

# The tools of the session's app a live session offers beside STS_TOOLS
# while its tools are on: each as the registry defines it and as the app
# runs it in a typed chat.
module WebSocketHelper
  # The tool groups taken from the app, where the app has them.
  STS_APP_TOOL_GROUPS = %i[wikipedia manual file_operations drawio mermaid syntax_tree music_features music_examples
                           backing_track image_creation image_creation_gemini image_creation_xai tikz speech_file].freeze
  # Seconds a tool of the app may take, and one that draws or writes a score.
  STS_APP_TOOL_TIMEOUT = 30
  STS_APP_MAKING_TIMEOUT = 60
  STS_APP_MAKING_GROUPS = %i[drawio mermaid syntax_tree music_features music_examples backing_track].freeze
  # The groups whose tools run in the background (sts_background_tools.rb).
  STS_APP_BACKGROUND_GROUPS = %i[image_creation image_creation_gemini image_creation_xai tikz speech_file].freeze

  # name → entry (as in STS_TOOLS) for the tools of app_name's groups among
  # STS_APP_TOOL_GROUPS; a name STS_TOOLS has keeps its entry there.
  def self.sts_app_tools(app_name)
    app = defined?(APPS) && APPS[app_name.to_s]
    return {} unless app

    settings = app.settings
    imported = Array(settings[:imported_tool_groups] || settings["imported_tool_groups"])
               .map { |group| (group[:name] || group["name"]).to_sym }
    (STS_APP_TOOL_GROUPS & imported).each_with_object({}) do |group, table|
      MonadicSharedTools::Registry.tools_for(group).each do |spec|
        next if STS_TOOLS.key?(spec.name) || !app.respond_to?(spec.name)

        table[spec.name] = sts_app_tool_entry(app, spec, group)
      end
    end
  end

  # The tools a live session of this session's app can be offered: STS_TOOLS
  # and the app's own.
  def self.sts_tools_for(session)
    params = session.respond_to?(:[]) ? (session[:parameters] || session["parameters"]) : nil
    app_name = params.respond_to?(:[]) ? (params["app_name"] || params[:app_name]) : nil
    STS_TOOLS.merge(sts_app_tools(app_name))
  end

  def self.sts_app_tool_entry(app, spec, group = nil)
    {
      description: spec.description,
      parameters: sts_app_tool_schema(spec.parameters),
      records: true,
      timeout: STS_APP_MAKING_GROUPS.include?(group) ? STS_APP_MAKING_TIMEOUT : STS_APP_TOOL_TIMEOUT,
      background: STS_APP_BACKGROUND_GROUPS.include?(group),
      available?: ->(_provider, _session) { true },
      call: ->(args, session, context) { sts_run_app_tool(app, spec, args, session, context) }
    }
  end

  # The registry's parameters (a list) as a JSON Schema object.
  def self.sts_app_tool_schema(parameters)
    list = Array(parameters)
    properties = list.to_h do |param|
      property = { type: param[:type], description: param[:description] }
      property[:items] = param[:items] || { type: "string" } if param[:type] == "array"
      property[:enum] = param[:enum] if param[:enum]
      [param[:name].to_s, property]
    end
    { type: "object", properties: properties,
      required: list.select { |param| param[:required] }.map { |param| param[:name].to_s },
      additionalProperties: false }
  end

  # Runs the app's tool with the arguments the registry names, the session
  # and the work screen's caller from the server, under the turn's request.
  def self.sts_run_app_tool(app, spec, args, session, context)
    taken = app.method(spec.name).parameters.select { |kind, _| %i[key keyreq].include?(kind) }.map(&:last)
    given = Array(spec.parameters).each_with_object({}) do |param, hash|
      key = param[:name].to_s
      hash[key.to_sym] = args[key] if args.key?(key) && taken.include?(key.to_sym)
    end
    given[:session] = session if taken.include?(:session)
    caller = context[:workbench]
    given[:workbench] = caller if taken.include?(:workbench)
    # The chat the tool's thread works for (a preview's folder).
    Monadic::Workspace::ChatScope.for_chat(session)
    request = Monadic::Workspace::RequestContext.new(chat_id: caller.chat_id, request_id: caller.request_id,
                                                     tab: caller.tab, generation: caller.generation)
    result = Monadic::Workspace::RequestContext.with(request) { app.public_send(spec.name, **given) }
    sts_app_tool_said(result)
  end

  # What the model is told of a result: its words. A result that carries
  # pictures for a typed reply to check (a drawn diagram) gives its message.
  def self.sts_app_tool_said(result)
    return result unless result.is_a?(Hash)

    message = result[:message] || result["message"]
    message.is_a?(String) && !message.empty? ? message : result.to_json
  end
end
