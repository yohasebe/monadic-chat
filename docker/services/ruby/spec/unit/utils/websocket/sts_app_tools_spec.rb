# frozen_string_literal: true

require "spec_helper"
require "json"
require "monadic/utils/extra_logger"
require "monadic/utils/model_spec"
require "monadic/utils/gemini_omni_video"
require_relative "../../../../lib/monadic/utils/websocket"
require "monadic/utils/websocket/sts_stream_handler"

# A live session offers the tools of its app's groups beside its own, as
# the registry defines them, and runs them as the app does.
RSpec.describe "Live Conversation tools of the session's app" do
  let(:app_class) do
    Class.new do
      attr_reader :settings, :calls

      def initialize(groups)
        @settings = { imported_tool_groups: groups.map { |name| { name: name, visibility: "always" } } }
        @calls = []
      end

      def search_wikipedia(query:, language: "en")
        @calls << [:search_wikipedia, query, language, Monadic::Workspace::RequestContext.current&.request_id]
        { results: [query], language: language }
      end

      def read_wikipedia_article(title:, language: "en")
        { title: title, language: language }
      end

      def read_file_from_shared_folder(filepath:, workbench: nil)
        @calls << [:read_file_from_shared_folder, filepath, workbench]
        "read"
      end

      def search_manual(query:, limit: 3, session: nil)
        @calls << [:search_manual, query, session]
        "manual"
      end

      def preview_mermaid(code:, filename: nil, session: nil, workbench: nil)
        @calls << [:preview_mermaid, code, Monadic::Workspace::ChatScope.current&.session]
        { success: true, message: "The diagram is on the work screen.", validated_code: code, _image: "/tmp/a.png" }
      end

      def create_image(prompt:, session: nil, workbench: nil, time_limit: nil)
        @calls << [:create_image, time_limit]
        "image"
      end

      def fetch_web_content(url:, timeout: 10, session: nil, workbench: nil, time_limit: nil)
        @calls << [:fetch_web_content, url, time_limit]
        { success: true }
      end

      def play_chord(chord_name:, session: nil, workbench: nil)
        { success: true, notes: [chord_name] }
      end
    end
  end
  let(:app) { app_class.new(%i[wikipedia manual file_operations mermaid music_examples image_creation]) }
  let(:session) { { parameters: { "app_name" => "Probe" } } }
  let(:host) do
    Class.new do
      include WebSocketHelper
      attr_accessor :session
    end.new.tap { |h| h.session = session }
  end
  let(:caller) do
    Monadic::Workbench::Caller.new(chat_id: "c_1", epoch: 1, request_id: "r_turn", session: session, tab: "tab-1",
                                   generation: 1, voice: true)
  end

  before do
    stub_const("APPS", { "Probe" => app })
    allow(Monadic::Utils::ProgressiveToolManager).to receive(:closed_tool_names).and_return(Set.new)
  end

  def offered(state)
    host.send(:sts_offer_tools, state).map(&:first)
  end

  it "sorts every tool group of the registry by how a live session runs it" do
    kinds = WebSocketHelper::STS_APP_TOOL_KINDS
    expect(kinds.keys).to match_array(MonadicSharedTools::Registry.available_groups)
    expect(kinds.values.uniq - %i[short making background background_answer not_in_voice]).to be_empty
    expect(WebSocketHelper::STS_APP_TOOL_GROUPS).to match_array(kinds.keys - kinds.select { |_, k| k == :not_in_voice }.keys)
    expect(WebSocketHelper::STS_APP_MAKING_GROUPS).to all(satisfy { |g| kinds[g] == :making })
    expect(WebSocketHelper::STS_APP_BACKGROUND_GROUPS)
      .to match_array(kinds.select { |_, k| %i[background background_answer].include?(k) }.keys)
    expect(WebSocketHelper::STS_APP_ANSWER_GROUPS).to all(satisfy { |g| kinds[g] == :background_answer })
  end

  it "makes a video or music in the background, with more time than its generator waits" do
    groups = %i[video_creation_gemini video_creation_xai video_creation_meta music_creation_gemini]
    expect(groups.map { |g| WebSocketHelper::STS_APP_TOOL_KINDS[g] }).to all(eq(:background))
    expect(WebSocketHelper::STS_APP_JOB_TIMEOUTS.keys).to match_array(groups)
    expect(WebSocketHelper::STS_APP_JOB_TIMEOUTS[:video_creation_xai]).to be > 420
    expect(WebSocketHelper::STS_APP_JOB_TIMEOUTS[:video_creation_gemini])
      .to be > Monadic::Utils::GeminiOmniVideo::DEADLINE_SECONDS
    expect(WebSocketHelper::STS_APP_JOB_TIMEOUTS.values).to all(be > WebSocketHelper::STS_JOB_TIMEOUT)
  end

  it "offers the tools of the groups it takes that the app has and can run, while the session's tools are on" do
    names = offered({ tools_enabled: true, provider: "openai" })
    expect(names).to include("search_wikipedia", "read_wikipedia_article", "read_file_from_shared_folder",
                             "search_manual")
    # The app has no method for it.
    expect(names).not_to include("read_manual_page")
    expect(names).to include("preview_mermaid", "play_chord", "create_image")
  end

  it "offers none of them while the session's tools are off, or in an app without the groups" do
    expect(offered({ tools_enabled: false, provider: "openai" })).not_to include("search_wikipedia")
    stub_const("APPS", { "Probe" => app_class.new([]) })
    expect(offered({ tools_enabled: true, provider: "openai" })).not_to include("search_wikipedia")
  end

  it "keeps a live session's own entry for a name both have" do
    stub_const("WebSocketHelper::STS_APP_TOOL_GROUPS", %i[workbench])
    stub_const("APPS", { "Probe" => app_class.new(%i[workbench]) })
    allow(APPS["Probe"]).to receive(:respond_to?).and_return(true)
    table = WebSocketHelper.sts_tools_for(session)
    expect(table["look_at_workbench"]).to equal(WebSocketHelper::STS_TOOLS["look_at_workbench"])
  end

  it "gives the definition as a JSON Schema made from the registry's" do
    entry = WebSocketHelper.sts_tools_for(session)["read_wikipedia_article"]
    spec = MonadicSharedTools::Registry.tools_for(:wikipedia).find { |tool| tool.name == "read_wikipedia_article" }
    expect(entry[:description]).to eq(spec.description)
    expect(entry[:parameters][:type]).to eq("object")
    expect(entry[:parameters][:properties].keys).to eq(spec.parameters.map { |param| param[:name].to_s })
    expect(entry[:parameters][:required]).to eq(spec.parameters.select { |param| param[:required] }
                                                                .map { |param| param[:name].to_s })
    expect(entry[:parameters][:additionalProperties]).to be(false)
  end

  it "runs the app's tool with the named arguments only, under the turn's request" do
    state = { tools_enabled: true, provider: "openai" }
    offered(state)
    allow(WebSocketHelper).to receive(:sts_caller).and_return(caller)
    allow(host).to receive(:sts_focus_after)
    call = { name: "search_wikipedia", parsed_arguments: { "query" => "Kyoto", "session" => "x", "other" => 1 },
             request_id: "r_turn" }
    out = host.send(:sts_execute_tool_safely, call, state, "tab-1", session)
    expect(JSON.parse(out)).to eq("results" => ["Kyoto"], "language" => "en")
    expect(app.calls).to eq([[:search_wikipedia, "Kyoto", "en", "r_turn"]])
    expect(Monadic::Workspace::RequestContext.current).to be_nil
  end

  it "tells a tool that takes it the seconds it has before the session stops it, and one in the background nothing" do
    stub_const("APPS", { "Probe" => app_class.new(%i[web_search_tools]) })
    allow(WebSocketHelper).to receive(:sts_caller).and_return(caller)
    tools = WebSocketHelper.sts_tools_for(session)
    tools["fetch_web_content"][:call].call({ "url" => "https://example.com/", "time_limit" => 999 }, session,
                                           { workbench: caller })
    limit = tools["fetch_web_content"][:timeout] - WebSocketHelper::STS_APP_TOOL_MARGIN
    expect(APPS["Probe"].calls).to eq([[:fetch_web_content, "https://example.com/", limit]])

    stub_const("APPS", { "Probe" => app_class.new(%i[image_creation]) })
    WebSocketHelper.sts_tools_for(session)["create_image"][:call].call({ "prompt" => "a cat" }, session, { workbench: caller })
    expect(APPS["Probe"].calls).to eq([[:create_image, nil]])
  end

  it "gives the session and the work screen's caller from the server, whatever the arguments say" do
    state = { tools_enabled: true, provider: "openai" }
    offered(state)
    allow(WebSocketHelper).to receive(:sts_caller).and_return(caller)
    allow(host).to receive(:sts_focus_after)
    host.send(:sts_execute_tool_safely,
              { name: "read_file_from_shared_folder", parsed_arguments: { "filepath" => "a.txt", "workbench" => "x" },
                request_id: "r_turn" }, state, "tab-1", session)
    host.send(:sts_execute_tool_safely,
              { name: "search_manual", parsed_arguments: { "query" => "q", "session" => "x" }, request_id: "r_turn" },
              state, "tab-1", session)
    expect(app.calls).to eq([[:read_file_from_shared_folder, "a.txt", caller], [:search_manual, "q", session]])
  end

  it "leaves out an argument the registry names that the app's tool does not take" do
    state = { tools_enabled: true, provider: "openai" }
    offered(state)
    allow(WebSocketHelper).to receive(:sts_caller).and_return(caller)
    allow(host).to receive(:sts_focus_after)
    out = host.send(:sts_execute_tool_safely,
                    { name: "read_wikipedia_article", parsed_arguments: { "title" => "Kyoto", "offset" => 100 },
                      request_id: "r_turn" }, state, "tab-1", session)
    expect(JSON.parse(out)).to eq("title" => "Kyoto", "language" => "en")
  end

  it "does not run one in a turn with no request to record under" do
    state = { tools_enabled: true, provider: "openai" }
    offered(state)
    out = host.send(:sts_execute_tool_safely, { name: "search_wikipedia", parsed_arguments: { "query" => "Kyoto" } },
                    state, "tab-1", session)
    expect(out).to include("was not run")
    expect(app.calls).to be_empty
  end

  it "tells a session that can make a video to say what it will make first, and no other session" do
    state = { tools_enabled: true, provider: "xai", voice: "eve", instructions: "", language: "auto" }
    video = WebSocketHelper::STS_VIDEO_GUIDANCE
    expect(host.send(:sts_append_tools_guidance, "", state)).not_to include(video)

    entry = { description: "x", parameters: {}, available?: ->(*) { true }, call: ->(*) { "" } }
    allow(WebSocketHelper).to receive(:sts_tools_for).and_wrap_original do |original, *args|
      original.call(*args).merge("create_video" => entry)
    end
    expect(host.send(:sts_append_tools_guidance, "", state)).to include(video)
    expect(host.send(:sts_append_tools_guidance, "", state.merge(tools_enabled: false))).not_to include(video)
  end

  it "tells an xAI session how to use tools, as an OpenAI session is told" do
    state = { tools_enabled: true, provider: "xai", voice: "eve", instructions: "", language: "auto" }
    guidance = WebSocketHelper::STS_TOOLS_GUIDANCE
    expect(host.send(:build_xai_session_update_payload, state)[:session][:instructions]).to include(guidance)
    expect(host.send(:build_sts_session_update_payload, state.merge(provider: "openai"))[:session][:instructions])
      .to include(guidance)
    expect(host.send(:build_xai_session_update_payload, state.merge(tools_enabled: false))[:session][:instructions].to_s)
      .not_to include(guidance)
  end

  it "takes no tool of a second opinion or of video analysis, whatever the app has" do
    kept_out = %i[second_opinion video_analysis]
    registry = MonadicSharedTools::Registry
    having_all = Class.new do
      define_method(:settings) { { imported_tool_groups: registry::TOOL_GROUPS.keys.map { |name| { name: name } } } }
      define_method(:respond_to?) { |*| true }
    end
    stub_const("APPS", { "Probe" => having_all.new })
    names = WebSocketHelper.sts_app_tools("Probe").keys
    refused = kept_out.flat_map { |group| registry.tools_for(group).map { |tool| tool.name.to_s } }

    expect(refused).to include("offer_second_opinion", "ask_second_opinion")
    expect(names & refused).to be_empty
    expect(names).to include("search_wikipedia", "preview_drawio")
  end

  it "runs the analysis of a file on the work screen in the background and gives the model what it says" do
    registry = MonadicSharedTools::Registry
    having_all = Class.new do
      define_method(:settings) { { imported_tool_groups: registry::TOOL_GROUPS.keys.map { |name| { name: name } } } }
      define_method(:respond_to?) { |*| true }
    end
    stub_const("APPS", { "Probe" => having_all.new })
    tools = WebSocketHelper.sts_app_tools("Probe")
    %w[analyze_media critique_music].each do |name|
      expect(tools[name]).to include(background: true, answers: true)
    end
    expect(tools["create_image"]).to include(background: true, answers: false)
    # The model speaks itself: the call has no sentence for the reply.
    expect(tools["create_image"][:parameters].to_s).to include("prompt")
    expect(tools["create_image"][:parameters].to_s).not_to include("say")
  end

  it "lets one take longer than a live session's own short tools, and one that draws longer still" do
    tools = WebSocketHelper.sts_tools_for(session)
    expect(tools["search_wikipedia"][:timeout]).to be > WebSocketHelper::STS_TOOLS_TIMEOUT
    expect(tools["preview_mermaid"][:timeout]).to be > tools["search_wikipedia"][:timeout]
  end

  it "tells the model the words of a result that carries pictures, in the session's chat" do
    state = { tools_enabled: true, provider: "openai" }
    offered(state)
    allow(WebSocketHelper).to receive(:sts_caller).and_return(caller)
    allow(host).to receive(:sts_focus_after)
    out = nil
    Thread.new do
      out = host.send(:sts_execute_tool_safely,
                      { name: "preview_mermaid", parsed_arguments: { "code" => "graph TD; A-->B" }, request_id: "r_turn" },
                      state, "tab-1", session)
    end.join
    expect(out).to eq("The diagram is on the work screen.")
    expect(app.calls).to eq([[:preview_mermaid, "graph TD; A-->B", session]])
  end

  it "gives a result with no message as JSON" do
    state = { tools_enabled: true, provider: "openai" }
    offered(state)
    allow(WebSocketHelper).to receive(:sts_caller).and_return(caller)
    allow(host).to receive(:sts_focus_after)
    out = host.send(:sts_execute_tool_safely,
                    { name: "play_chord", parsed_arguments: { "chord_name" => "C" }, request_id: "r_turn" }, state, "tab-1",
                    session)
    expect(JSON.parse(out)).to eq("success" => true, "notes" => ["C"])
  end
end
