# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/utils/privacy/taint"
require_relative "../../../lib/monadic/wikipedia_setting"

# The sources every app offers beside the work screen: Monadic Chat's
# manual and Wikipedia. The app's desk (`help`, `wikipedia`) and the setting
# (WIKIPEDIA_IN_CHATS) leave them out, and a call of a tool left out runs
# nothing.
RSpec.describe "The manual and Wikipedia an app offers" do
  let(:desk) { Monadic::Workbench::Desk }
  let(:guard) { Monadic::Utils::ToolDispatchGuard }
  let(:manager) { Monadic::Utils::ProgressiveToolManager }
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:taint) { Monadic::Utils::Privacy::Taint }
  let(:manual_tools) { %w[search_manual read_manual_page] }
  let(:wikipedia_tools) { %w[search_wikipedia read_wikipedia_article] }

  after do
    words::LOCK.synchronize { words::TABLES.clear }
    taint::LOCK.synchronize { taint::CHATS.clear }
  end

  def app_with(name, provider = "openai", &block)
    MonadicDSL.app(name) do
      description "x"
      llm { provider provider }
      instance_eval(&block) if block
    end
  end

  def tool_names(tools)
    list = tools.is_a?(Hash) ? Array(tools["function_declarations"] || tools[:function_declarations]) : Array(tools)
    list.map { |tool| guard.name_of(tool) }
  end

  def apps(**desks)
    stub_const("APPS", desks.to_h { |name, value| [name.to_s, Struct.new(:settings).new(value ? { desk: value } : {})] })
  end

  def chat_session(app)
    { chat_id: Monadic::Workspace::Ids.generate(:chat), messages: [], parameters: { "app_name" => app } }
  end

  def function(name) = { "type" => "function", "function" => { "name" => name } }

  def offered(app, session, names)
    body = { "tools" => names.map { |name| function(name) } }
    Class.new { include BaseVendorHelper }.new.offer_tools!(body, session, app, provider: "openai", model: "spec-model")
    guard.offered_names(body["tools"]).to_a
  end

  describe "the desk settings" do
    it "offers both by default" do
      expect(desk::DEFAULTS).to include(help: true, wikipedia: true)
      expect(desk.closed_tool_names(desk::DEFAULTS)).to be_empty
    end

    it "leaves out the tools of each setting that is false" do
      expect(desk.closed_tool_names(desk::DEFAULTS.merge(help: false))).to contain_exactly(*manual_tools)
      expect(desk.closed_tool_names(desk::DEFAULTS.merge(wikipedia: false))).to contain_exactly(*wikipedia_tools)
    end

    it "keeps the setting written in MDSL" do
      expect(app_with("DeskSourcesOff") { desk { help false; wikipedia false } }.settings[:desk])
        .to include(help: false, wikipedia: false)
    end

    {
      "a string" => [proc { desk { help "false" } }, /DeskSourcesBad.*desk help must be one of true, false/],
      "a symbol" => [proc { desk { wikipedia :off } }, /DeskSourcesBad.*desk wikipedia must be one of true, false/],
      "nil" => [proc { desk { wikipedia nil } }, /DeskSourcesBad.*desk wikipedia must be one of true, false/]
    }.each do |what, (block, message)|
      it "fails the app's load for #{what}" do
        expect { app_with("DeskSourcesBad", &block) }.to raise_error(MonadicDSL::ConfigurationError, message)
      end
    end
  end

  describe "every app" do
    %w[openai claude gemini grok deepseek ollama].each do |provider|
      it "has the tools with #{provider}, and the module that runs them" do
        state = app_with("DeskSources#{provider.capitalize}", provider)
        expect(tool_names(state.settings[:tools])).to include(*manual_tools, *wikipedia_tools)
        expect(state.settings[:imported_tool_groups].map { |g| g[:name] }).to include(:manual, :wikipedia)
      end
    end

    it "keeps a tool of its own of the same name, and its method, instead of the group" do
      state = app_with("DeskSourcesOwn") do
        tools { define_tool("search_wikipedia", "own") { parameter :search_query, "string", "q", required: true } }
      end
      expect(tool_names(state.settings[:tools]).count("search_wikipedia")).to eq(1)
      expect(tool_names(state.settings[:tools])).not_to include("read_wikipedia_article")
      expect(state.settings[:imported_tool_groups].map { |g| g[:name] }).not_to include(:wikipedia)
    end
  end

  describe "the tools offered and run" do
    before { apps(NoSources: { help: false, wikipedia: false }, PlainApp: nil) }

    it "leaves out what the desk leaves out and refuses a call of it, even when a request listed it" do
      session = chat_session("NoSources")
      expect(offered("NoSources", session, manual_tools + wikipedia_tools)).to be_empty
      guard.record!(session, "NoSources", (manual_tools + wikipedia_tools).map { |name| function(name) })
      (manual_tools + wikipedia_tools).each do |name|
        expect(guard.refusal(session, "NoSources", name)).to start_with("❌ Unknown tool: #{name}.")
      end
    end

    it "leaves Wikipedia out while the setting is off, in every app, and refuses a call of it" do
      stub_const("CONFIG", { Monadic::WikipediaSetting::KEY => "false" })
      session = chat_session("PlainApp")
      expect(offered("PlainApp", session, manual_tools + wikipedia_tools)).to eq(manual_tools)
      guard.record!(session, "PlainApp", wikipedia_tools.map { |name| function(name) })
      wikipedia_tools.each { |name| expect(guard.refusal(session, "PlainApp", name)).not_to be_nil }
    end

    it "reads the setting as off only for false, in any case or spacing" do
      { "false" => false, " False " => false, "true" => true, "" => true, nil => true }.each do |value, on|
        stub_const("CONFIG", { Monadic::WikipediaSetting::KEY => value })
        expect(Monadic::WikipediaSetting.on?).to be(on)
      end
    end

    it "offers both while the setting is on or unset" do
      [{}, { Monadic::WikipediaSetting::KEY => "true" }].each do |config|
        stub_const("CONFIG", config)
        expect(offered("PlainApp", chat_session("PlainApp"), manual_tools + wikipedia_tools))
          .to eq(manual_tools + wikipedia_tools)
      end
    end

    it "offers both in a chat that hides words" do
      session = chat_session("PlainApp").tap { |s| words.start!(s).confirm!("Ada Lovelace", "PERSON") }
      expect(offered("PlainApp", session, manual_tools + wikipedia_tools)).to eq(manual_tools + wikipedia_tools)
    end
  end

  describe "the built-in apps" do
    before(:all) { TestAppLoader.load_all_apps }

    # The desk of each app of the MDSL files that ship.
    def desks
      built_in = Dir.glob(File.expand_path("../../../apps/**/*.mdsl", __dir__))
                    .map { |file| File.read(file)[/^app\s+"([^"]+)"/, 1].gsub(/\s+/, "") }
      MonadicApp.subclasses.each_with_object({}) do |klass, all|
        settings = klass.instance_variable_get(:@settings) || {}
        name = settings[:app_name] || settings["app_name"]
        next unless built_in.include?(name)

        all[name] = desk.for_app(nil).merge((settings[:desk] || settings["desk"] || {}).transform_keys(&:to_sym))
      end
    end

    it "leave both out of translation, interpretation and language practice, and the manual out of Monadic Help" do
      off = desks.select { |_, value| !value[:help] || !value[:wikipedia] }
      expect(off.keys.grep_v(/\A(Translate|VoiceInterpreter|LanguagePractice|MonadicHelp)/)).to be_empty
      off.each do |name, value|
        expected = name.start_with?("MonadicHelp") ? { help: false, wikipedia: true } : { help: false, wikipedia: false }
        expect(value.slice(:help, :wikipedia)).to eq(expected), name
      end
      expect(off.keys).to include("TranslateOpenAI", "VoiceInterpreterOpenAI", "LanguagePracticeClaude", "MonadicHelpOpenAI")
    end
  end
end
