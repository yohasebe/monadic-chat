# frozen_string_literal: true

require_relative "../../shared_tools/registry"
require_relative "../../workspace/request_context"
require_relative "../../workspace/chat_scope"

# The tools of the session's app a live session offers beside STS_TOOLS
# while its tools are on: each as the registry defines it and as the app
# runs it in a typed chat.
module WebSocketHelper
  # How a live session runs each tool group of the registry, where the app
  # has it: :short (answers within STS_APP_TOOL_TIMEOUT), :making (draws or
  # writes a score, within STS_APP_MAKING_TIMEOUT), :background (runs while
  # the conversation goes on and shows what it made; sts_background_tools.rb),
  # :background_answer (runs the same way, and what it says is given to the
  # model, not shown), or :not_in_voice (not offered). Every group of the
  # registry is here.
  STS_APP_TOOL_KINDS = {
    wikipedia: :short,
    manual: :short,
    file_operations: :short,
    workbench: :short,
    web_search_tools: :short,
    drawio: :making,
    mermaid: :making,
    syntax_tree: :making,
    music_features: :making,
    music_examples: :making,
    backing_track: :making,
    image_creation: :background,
    image_creation_gemini: :background,
    image_creation_xai: :background,
    image_creation_meta: :background,
    tikz: :background,
    speech_file: :background,
    media: :background_answer,
    music_critique: :background_answer,
    video_creation_gemini: :background,
    video_creation_xai: :background,
    video_creation_meta: :background,
    music_creation_gemini: :background,
    app_creation: :not_in_voice,
    audio_transcription: :not_in_voice,
    browser: :not_in_voice,
    documents: :not_in_voice,
    file_reading: :not_in_voice,
    image_analysis: :not_in_voice,
    jupyter_operations: :not_in_voice,
    library_search: :not_in_voice,
    notebooks: :not_in_voice,
    parallel_dispatch: :not_in_voice,
    parallel_python_execution: :not_in_voice,
    past_chats: :not_in_voice,
    planning: :not_in_voice,
    python_execution: :not_in_voice,
    second_opinion: :not_in_voice,
    session_context: :not_in_voice,
    verification: :not_in_voice,
    video_analysis: :not_in_voice
  }.freeze
  # Tools of a group offered in voice that a live session leaves out: its
  # own search_web searches the web, and fetch_web_content reads a page.
  STS_APP_TOOLS_LEFT_OUT = %w[tavily_search tavily_fetch].freeze
  STS_APP_TOOL_GROUPS = STS_APP_TOOL_KINDS.reject { |_, kind| kind == :not_in_voice }.keys.freeze
  STS_APP_MAKING_GROUPS = STS_APP_TOOL_KINDS.select { |_, kind| kind == :making }.keys.freeze
  STS_APP_ANSWER_GROUPS = STS_APP_TOOL_KINDS.select { |_, kind| kind == :background_answer }.keys.freeze
  STS_APP_BACKGROUND_GROUPS = (STS_APP_TOOL_KINDS.select { |_, kind| kind == :background }.keys +
                               STS_APP_ANSWER_GROUPS).freeze
  # Seconds a background tool may take where its generator waits longer
  # than STS_JOB_TIMEOUT (a video, a song), with a little over its own wait.
  STS_APP_JOB_TIMEOUTS = { video_creation_gemini: 600, video_creation_xai: 480, video_creation_meta: 600,
                           music_creation_gemini: 360 }.freeze
  # Seconds a tool of the app may take, and one that draws or writes a score.
  STS_APP_TOOL_TIMEOUT = 30
  STS_APP_MAKING_TIMEOUT = 60
  # Seconds kept back from a tool's limit when it is told how long it has
  # (time_limit:), for it to finish what it writes before it is stopped.
  STS_APP_TOOL_MARGIN = 5

  # name → entry (as in STS_TOOLS) for the tools of app_name's groups among
  # STS_APP_TOOL_GROUPS; a name STS_TOOLS has keeps its entry there.
  def self.sts_app_tools(app_name)
    app = defined?(APPS) && APPS[app_name.to_s]
    return {} unless app

    settings = app.settings
    imported = Array(settings[:imported_tool_groups] || settings["imported_tool_groups"])
               .map { |group| (group[:name] || group["name"]).to_sym }
    table = (STS_APP_TOOL_GROUPS & imported).each_with_object({}) do |group, tools|
      MonadicSharedTools::Registry.tools_for(group).each do |spec|
        # The model speaks itself: it is not asked for the sentence a reply shows first.
        spec.parameters = spec.parameters.reject { |param| param == MonadicSharedTools::SayFirst::PARAMETER }
        next if STS_TOOLS.key?(spec.name) || STS_APP_TOOLS_LEFT_OUT.include?(spec.name) || !app.respond_to?(spec.name)

        tools[spec.name] = sts_app_tool_entry(app, spec, group)
      end
    end
    answering = table.select { |_, entry| entry[:answers] }.keys
    table[STS_JOB_RESULT_TOOL] = sts_job_result_entry(answering) unless answering.empty?
    table
  end

  # read_job_result, offered while one of the tools that answer (names) is
  # open to the chat.
  def self.sts_job_result_entry(names)
    {
      description: "Read what a tool you started earlier found (#{names.join(', ')}), once you are told it is done.",
      parameters: { type: "object", properties: {}, additionalProperties: false },
      available?: ->(_provider, sess) { (names - Monadic::Utils::ProgressiveToolManager.withheld_tool_names(sess).to_a).any? },
      call: ->(_args, sess, context) { sts_read_job_result(context[:bridge], sess) }
    }
  end

  # The tools a live session of this session's app can be offered: STS_TOOLS
  # and the app's own.
  def self.sts_tools_for(session)
    params = session.respond_to?(:[]) ? (session[:parameters] || session["parameters"]) : nil
    app_name = params.respond_to?(:[]) ? (params["app_name"] || params[:app_name]) : nil
    STS_TOOLS.merge(sts_app_tools(app_name))
  end

  def self.sts_app_tool_entry(app, spec, group = nil)
    timeout = STS_APP_MAKING_GROUPS.include?(group) ? STS_APP_MAKING_TIMEOUT : STS_APP_TOOL_TIMEOUT
    background = STS_APP_BACKGROUND_GROUPS.include?(group)
    {
      description: spec.description,
      parameters: sts_app_tool_schema(spec.parameters),
      records: true,
      timeout: timeout,
      background: background,
      answers: STS_APP_ANSWER_GROUPS.include?(group),
      job_timeout: STS_APP_JOB_TIMEOUTS[group],
      available?: ->(_provider, _session) { true },
      call: lambda do |args, session, context|
        sts_run_app_tool(app, spec, args, session, context, time_limit: background ? nil : timeout - STS_APP_TOOL_MARGIN)
      end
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
  # A tool that takes time_limit: is told the seconds it has.
  def self.sts_run_app_tool(app, spec, args, session, context, time_limit: nil)
    taken = app.method(spec.name).parameters.select { |kind, _| %i[key keyreq].include?(kind) }.map(&:last)
    given = Array(spec.parameters).each_with_object({}) do |param, hash|
      key = param[:name].to_s
      hash[key.to_sym] = args[key] if args.key?(key) && taken.include?(key.to_sym)
    end
    given[:session] = session if taken.include?(:session)
    given[:time_limit] = time_limit if time_limit && taken.include?(:time_limit)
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
