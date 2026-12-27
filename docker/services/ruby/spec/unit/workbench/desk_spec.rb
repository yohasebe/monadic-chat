# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "fileutils"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/workbench/whiteboard"
require_relative "../../../lib/monadic/utils/privacy/taint"
require_relative "../../../lib/monadic/utils/function_call_error_handler"
require_relative "../../../lib/monadic/utils/interaction_utils"

# An app's `desk` block says the most the AI is offered of the work screen.
# The tools it leaves out are not offered and not run, the items of a kind it
# leaves out are neither read nor told, and a chat that hides words keeps its
# tools closed whatever the block says. The user's own use of the work
# screen does not depend on it.
RSpec.describe "The desk an app gives the AI" do
  let(:desk) { Monadic::Workbench::Desk }
  let(:guard) { Monadic::Utils::ToolDispatchGuard }
  let(:manager) { Monadic::Utils::ProgressiveToolManager }
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:taint) { Monadic::Utils::Privacy::Taint }
  let(:workbench_tools) { MonadicSharedTools::Registry::TOOL_GROUPS[:workbench][:tools].map { |t| t[:name].to_s } }

  after do
    words::LOCK.synchronize { words::TABLES.clear }
    taint::LOCK.synchronize { taint::CHATS.clear }
  end

  def app_with(name, &block)
    MonadicDSL.app(name) do
      description "x"
      llm { provider "openai" }
      instance_eval(&block) if block
    end
  end

  def apps(**desks)
    stub_const("APPS", desks.to_h { |name, value| [name.to_s, Struct.new(:settings).new(value ? { desk: value } : {})] })
  end

  def chat_session(app)
    { chat_id: Monadic::Workspace::Ids.generate(:chat), messages: [], parameters: { "app_name" => app } }
  end

  def function(name) = { "type" => "function", "function" => { "name" => name } }

  describe "the block in MDSL" do
    it "makes the same app when it is left out, empty, or writes the defaults" do
      plain = app_with("DeskSpecPlain")
      empty = app_with("DeskSpecEmpty") { desk {} }
      written = app_with("DeskSpecWritten") { desk { browser :operate; whiteboard :draw; files true } }

      [empty, written].each do |state|
        expect(state.settings).not_to have_key(:desk)
        expect(state.settings[:tools]).to eq(plain.settings[:tools])
      end
      expect(desk.for_app("DeskSpecPlain")).to eq(desk::DEFAULTS)
    end

    it "keeps the settings that narrow the desk, with the defaults for the rest" do
      state = app_with("DeskSpecNarrow") { desk { browser :off } }
      expect(state.settings[:desk]).to eq({ browser: :off, whiteboard: :draw, files: true, help: true, wikipedia: true,
                                           second_opinion: true, media: true, diagrams: true, terminal: true })
    end

    it "reads the desk of an app registered as the server registers it" do
      require "active_support"
      require "active_support/core_ext/hash/indifferent_access"
      settings = ActiveSupport::HashWithIndifferentAccess.new(desk: { browser: :off, whiteboard: :look, files: true })
      stub_const("APPS", { "DeskApp" => Struct.new(:settings).new(settings) })
      expect(desk.for_app("DeskApp")).to eq({ browser: :off, whiteboard: :look, files: true, help: true, wikipedia: true,
                                                    second_opinion: true, media: true, diagrams: true, terminal: true })
    end

    {
      "a value it does not take" => [proc { desk { browser :operat } }, /DeskSpecBad.*desk browser must be one of :operate, :look, :off/],
      "a setting it does not have" => [proc { desk { printer :on } }, /DeskSpecBad.*desk has no setting 'printer'/],
      "true written as a string" => [proc { desk { files "true" } }, /DeskSpecBad.*desk files must be one of true, false/],
      "a setting written twice with different values" =>
        [proc { desk { whiteboard :draw; whiteboard :off } }, /DeskSpecBad.*desk whiteboard is written twice/],
      "no block" => [proc { desk }, /DeskSpecBad.*desk takes a block/]
    }.each do |what, (block, message)|
      it "fails the app's load for #{what}" do
        expect { app_with("DeskSpecBad", &block) }.to raise_error(MonadicDSL::ConfigurationError, message)
      end
    end
  end

  describe "the tools offered and run" do
    before do
      apps(DeskApp: { browser: :off, whiteboard: :look, files: false }, PlainApp: nil)
      # As with a Python container built with LaTeX and the Music Analysis package.
      allow(MonadicSharedTools::Tikz).to receive(:installed?).and_return(true)
      allow(Monadic::Utils::MusicFeatures).to receive(:package_enabled?).and_return(true)
    end

    # These apps name no provider, so no provider can give them a second
    # opinion (SecondOpinion::Targets) nor analyse their media: those tools
    # are closed too. The browser's tools are closed where there is no
    # work screen (here).
    it "computes one set of the tools the desk leaves out" do
      expect(manager.closed_tool_names(chat_session("DeskApp"))).to contain_exactly(
        "draw_on_whiteboard", "show_on_workbench", "put_on_workbench", "point_at_workbench",
        "put_away_on_workbench", "find_on_workbench", "offer_second_opinion", "ask_second_opinion", "analyze_media",
        "measure_music", "critique_music", "play_chord", "play_scale", "play_interval", "play_progression",
        "generate_backing_track", "preview_drawio", "preview_mermaid", "render_syntax_tree", "generate_concept_diagram",
        "create_image", "edit_image", "make_speech_file", "create_video", "create_music", "make_notebook", "change_notebook",
        *MonadicSharedTools::BrowserTools::NAMES
      )
      expect(manager.closed_tool_names(chat_session("PlainApp")))
        .to contain_exactly("offer_second_opinion", "ask_second_opinion", "analyze_media",
                            *MonadicSharedTools::BrowserTools::NAMES)
      expect(manager.closed_tool_names(chat_session("PlainApp"), app: "DeskApp"))
        .to eq(manager.closed_tool_names(chat_session("DeskApp")))
    end

    it "leaves out the tools that run code and commands where the terminal is off" do
      apps(NoTerminal: { terminal: false }, PlainApp: nil)
      run_tools = %i[python_execution parallel_python_execution notebooks].flat_map do |group|
        MonadicSharedTools::Registry::TOOL_GROUPS[group][:tools].map { |tool| tool[:name].to_s }
      end
      expect(run_tools).to include("run_code", "run_bash_command")
      expect(manager.closed_tool_names(chat_session("NoTerminal"))).to include(*run_tools)
      expect(manager.closed_tool_names(chat_session("PlainApp")) & run_tools).to be_empty
    end

    it "leaves them out of the request and refuses a call of one, even when a request listed it" do
      session = chat_session("DeskApp")
      helper = Class.new { include BaseVendorHelper }.new
      body = { "tools" => workbench_tools.map { |name| function(name) } }
      helper.offer_tools!(body, session, "DeskApp", provider: "openai", model: "spec-model")

      expect(guard.offered_names(body["tools"]).to_a).to eq([])
      guard.record!(session, "DeskApp", [function("draw_on_whiteboard"), function("look_at_workbench")])
      expect(guard.refusal(session, "DeskApp", "draw_on_whiteboard")).to start_with("❌ Unknown tool: draw_on_whiteboard.")
      expect(guard.refusal(session, "DeskApp", "look_at_workbench")).to be_nil
      expect(guard.refusal(session, "DeskApp", "made_up_tool")).not_to be_nil
    end

    it "runs nothing for such a call, on the path every provider's helper takes" do
      called = []
      app = Struct.new(:settings).new({ desk: { browser: :off, whiteboard: :look, files: false } })
      app.define_singleton_method(:draw_on_whiteboard) { |**| called << :draw }
      stub_const("APPS", { "DeskApp" => app })
      session = chat_session("DeskApp")
      helper = Class.new do
        include BaseVendorHelper
        include InteractionUtils
        include FunctionCallErrorHandler
      end.new
      guard.record!(session, "DeskApp", [function("draw_on_whiteboard")])

      result = helper.run_tool_call("DeskApp", session, "draw_on_whiteboard", {}, call_id: "c1", error_text: ->(e) { e.message })
      expect(called).to be_empty
      expect(result.value).to start_with("❌ Unknown tool")
      [OpenAIHelper, ClaudeHelper, GeminiHelper, GrokHelper, MistralHelper, CohereHelper, DeepSeekHelper, OllamaHelper]
        .each { |mod| expect(mod.instance_method(:run_tool_call).owner).to eq(ToolRun), mod.name }
    end

    it "leaves them out of a live conversation and refuses a call of one there" do
      session = chat_session("DeskApp")
      host = Class.new { include WebSocketHelper }.new
      host.define_singleton_method(:session) { session }
      state = { provider: "openai", tools_enabled: false }
      offered = host.sts_offer_tools(state).map(&:first)

      expect(offered).to include("look_at_workbench")
      expect(offered).not_to include("draw_on_whiteboard", "put_on_workbench", "point_at_workbench")
      state[:offered_tool_names] = ["draw_on_whiteboard"]
      call = { name: "draw_on_whiteboard", parsed_arguments: {} }
      expect(host.send(:sts_execute_tool_safely, call, state, "tab-1", session)).to start_with("❌ Unknown tool")
    end

    it "tells a live conversation only of the work screen tools it is offered" do
      allow(Monadic::WorkScreen).to receive(:available?).and_return(true)
      host = Class.new { include WebSocketHelper }.new
      session = chat_session("DeskApp")
      host.define_singleton_method(:session) { session }
      guidance = host.sts_append_tools_guidance("", { provider: "openai", tools_enabled: false })

      expect(guidance).to include("look_at_workbench", "write_section")
      expect(guidance).not_to include("point_at_workbench", "draw_on_whiteboard")

      session = chat_session("PlainApp")
      full = host.sts_append_tools_guidance("", { provider: "openai", tools_enabled: false })
      code = [Monadic::Utils::ProgressiveToolManager::LIVE_ASK, Monadic::Utils::ProgressiveToolManager::LIVE_RUN]
      expect(full).to eq(WebSocketHelper::STS_WORKBENCH_GUIDANCE_PARTS.reject { |tools, _| Array(tools).intersect?(code) }
                                                                    .map(&:last).join.strip)
    end

    it "tells a live conversation of marked terminal lines only with look_at_workbench and a code tool" do
      host = Class.new { include WebSocketHelper }.new
      marked = "look_at_workbench reads the lines the user marked"
      %w[ask_to_run_code run_code].each do |code|
        expect(host.sts_workbench_guidance([code])).to include("terminal tab")
        expect(host.sts_workbench_guidance([code])).not_to include(marked)
        expect(host.sts_workbench_guidance([code, "look_at_workbench"]).scan(marked).size).to eq(1)
      end
      expect(host.sts_workbench_guidance(["look_at_workbench"])).not_to include(marked, "terminal tab")
    end

    it "tells a live conversation of the terminal with the code tool it is offered" do
      host = Class.new { include WebSocketHelper }.new
      ask = host.sts_workbench_guidance(["ask_to_run_code"])
      expect(ask).to include("terminal tab", "ask_to_run_code")
      expect(ask).not_to include("run the code with run_code")
      run = host.sts_workbench_guidance(["run_code"])
      expect(run).to include("terminal tab", "run the code with run_code")
      expect(run).not_to include("ask_to_run_code")
    end

    it "tells a live conversation nothing of the work screen when none of its tools is offered" do
      host = Class.new { include WebSocketHelper }.new
      expect(host.sts_workbench_guidance([])).to eq("")
      expect(host.sts_workbench_guidance(["get_current_time"])).to eq("")
    end

    it "keeps a chat that hides words closed whatever the desk offers" do
      session = chat_session("PlainApp").tap { |s| words.start!(s).confirm!("Ada Lovelace", "PERSON") }
      helper = Class.new { include BaseVendorHelper }.new
      body = { "tools" => workbench_tools.map { |name| function(name) } }
      helper.offer_tools!(body, session, "PlainApp", provider: "openai", model: "spec-model")

      expect(body).not_to have_key("tools")
      expect(manager.closed_tool_names(session)).to include(*workbench_tools)
      workbench_tools.each { |name| expect(guard.refusal(session, "PlainApp", name)).not_to be_nil }
    end

    it "refuses a tool closed for a chat that hides words even when a request listed it" do
      session = chat_session("PlainApp").tap { |s| words.start!(s).confirm!("Ada Lovelace", "PERSON") }
      guard.record!(session, "PlainApp", %w[show_on_workbench read_file_from_shared_folder library_search].map { |n| function(n) })

      expect(guard.refusal(session, "PlainApp", "show_on_workbench")).to start_with("❌ Unknown tool: show_on_workbench.")
      expect(guard.refusal(session, "PlainApp", "read_file_from_shared_folder")).not_to be_nil
      expect(guard.refusal(session, "PlainApp", "library_search")).to be_nil
    end
  end

  describe "the items on the work screen" do
    around do |example|
      Dir.mktmpdir("desk-items") do |dir|
        @data = File.join(dir, "data")
        @state = File.join(dir, "state")
        FileUtils.mkdir_p([@data, @state])
        @data = File.realpath(@data)
        example.run
      end
    end

    let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
    let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
    let(:epoch) { Monadic::Workspace::Chats.epoch(chat) }
    let(:origin) { { actor: :user, source: :panel, tab: "tab-1", generation: 1 } }
    let(:board) { Monadic::Workbench::Board.for(chat, store: store) }
    let(:session) { { chat_id: chat, messages: [], parameters: { "app_name" => "DeskApp" } } }
    let(:caller_of) do
      Monadic::Workbench::Caller.new(chat_id: chat, epoch: epoch, request_id: "r_1", session: session,
                                     tab: "tab-1", generation: 1)
    end
    let(:tools) { Class.new { include MonadicSharedTools::WorkbenchTools }.new }

    before do
      allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
      allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
      allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
      allow(Monadic::Workbench::Channel).to receive(:changed)
      @live = Monadic::Workbench::Board.live
      Monadic::Workbench::Board.reset!
      Monadic::Workbench::Board.live = ->(tab) { tab == "tab-1" ? 1 : nil }
    end

    after do
      Monadic::Workbench::Board.live = @live
      Monadic::Workspace::Ledger.clear_unsettled!
    end

    def whiteboard
      Monadic::Workbench::Whiteboard.create(chat, app_name: "DeskApp", origin: origin, epoch: epoch)
    end

    def browser
      board.add_browser(instance: "spec-browser", origin: origin, epoch: epoch)
      board.snapshot[:items].find { |item| (item[:kind] || item["kind"]).to_s == "browser" }
    end

    def id_of(item) = item[:id] || item["id"]

    def put_away_file(name, text = "text\n")
      File.write(File.join(@data, name), text)
      item, = board.add_file(path: name, origin: origin, epoch: epoch)
      board.move(item_id: item["id"], to: "stash", origin: origin, epoch: epoch)
      item
    end

    context "when the browser is off and the whiteboard is drawn on" do
      before { apps(DeskApp: { browser: :off, whiteboard: :draw, files: true }) }

      it "looks at the whiteboard but not at the browser through the same tool" do
        drawn = whiteboard
        expect(tools.look_at_workbench(item: drawn["id"], workbench: caller_of).to_s).not_to include("not_in_this_app")
        browser
        expect(tools.look_at_workbench(workbench: caller_of).to_s)
          .to eq("❌ Nothing was looked at in the work screen (not_in_this_app): #{desk::NOT_IN_THIS_APP}.")
        expect(tools.show_on_workbench(item: id_of(browser), workbench: caller_of)).to include(desk::NOT_IN_THIS_APP)
      end

      it "tells only how many browsers there are, nothing of them" do
        drawn = whiteboard
        browser
        observation = Monadic::Workbench::Observation.for_request(chat_id: chat, tab: "tab-1", generation: 1,
                                                                   request_id: "r_1", desk: desk.for_app("DeskApp"))
        screen = observation.data["work_screen"]

        expect(screen["items"].map { |item| item["id"] }).to eq([drawn["id"]])
        expect(screen["not_shown_here"]).to eq({ "browser" => 1 })
        expect(screen["selected"]).to be_nil
        expect(JSON.generate(screen)).not_to include("spec-browser")
        expect(Array(screen.dig("changes", "recent")).map { |c| c["kind"] }).not_to include("browser")
        expect(observation.render).to include(Monadic::Workbench::Observation::NOT_SHOWN_NOTE)
      end

      it "tells nothing of the browser, not even that the user operated it" do
        operator = MonadicSharedTools::BrowserOperator
        operator.reset!
        operator.enabled = true
        drawn = whiteboard
        item = browser
        op = operator.claim(chat, 1, Object.new)
        operator.acted(chat, op)
        operator.page_seen(chat, 1, url: "https://example.com/secret-page", title: "Secret page")
        reported = { "in_view" => [{ "item_id" => id_of(item), "version" => item[:version] || item["version"] },
                                   { "item_id" => drawn["id"], "version" => drawn.dig("file", "sha256") }] }
        observation = Monadic::Workbench::Observation.for_request(chat_id: chat, tab: "tab-1", generation: 1, request_id: "r_1",
                                                                   reported: reported, desk: desk.for_app("DeskApp"))
        screen = observation.data["work_screen"]
        text = JSON.generate(screen)

        expect(screen).not_to have_key("user_operated_browser")
        expect(screen["not_shown_here"]).to eq({ "browser" => 1 })
        expect(screen["in_view"]).to eq([drawn["id"]])
        expect(screen["selected"]).to be_nil
        expect(Array(screen.dig("changes", "recent")).map { |c| c["item"] }).not_to include(id_of(item))
        %W[#{id_of(item)} spec-browser example.com Secret browser:].each { |part| expect(text).not_to include(part) }
      ensure
        operator&.reset!
      end

      it "leaves the user's own use of the browser as it is" do
        item = browser
        board.accept(item_id: id_of(item), action: "remove", operation_id: "op-spec-1", epoch: epoch, sha256: item[:version] || item["version"])
        expect(board.snapshot[:items].map { |i| id_of(i) }).not_to include(id_of(item))
      end
    end

    context "when files are off" do
      before { apps(DeskApp: { browser: :look, whiteboard: :draw, files: false }) }

      it "does not search the files' drawer, and finds a put-away whiteboard in the whiteboard's" do
        put_away_file("notes.txt")
        drawn = put_away_file("old.wb.json", JSON.generate({ "shapes" => [] }))
        expect(tools.find_on_workbench(name: "", workbench: caller_of)).to include(desk::NOT_IN_THIS_APP)
        found = JSON.parse(tools.find_on_workbench(name: "", area: "whiteboard", workbench: caller_of))

        expect(found["area"]).to eq("whiteboard")
        expect(found["matches"]).to eq(1)
        expect(found["put_away"].map { |item| item["id"] }).to eq([drawn["id"]])
      end

      it "refuses to put a file away" do
        File.write(File.join(@data, "a.txt"), "a\n")
        item, = board.add_file(path: "a.txt", origin: origin, epoch: epoch)
        expect(tools.put_away_on_workbench(item: item["id"], workbench: caller_of)).to include(desk::NOT_IN_THIS_APP)
        expect(board.item(item["id"])["place"]).not_to eq("stash")
      end
    end

    it "tells and finds everything with the defaults" do
      apps(DeskApp: nil)
      put_away_file("notes.txt")
      found = JSON.parse(tools.find_on_workbench(name: "notes", workbench: caller_of))
      expect(found["matches"]).to eq(1)
    end
  end
end
