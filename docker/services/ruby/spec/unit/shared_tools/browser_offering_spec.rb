# frozen_string_literal: true

require_relative "../../spec_helper"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/utils/privacy/taint"
require_relative "../../../lib/monadic/shared_tools/browser_tools"
require_relative "../../../lib/monadic/mcp/conduit"
require_relative "../../support/tool_offer_connection"

# Where the browser's tools are offered (the app's desk, the work screen,
# the chat's sink, a live conversation, never the MCP server), and how the
# user's agreement to press a button is taken.
RSpec.describe "The AI's browser tools offered" do
  let(:desk) { Monadic::Workbench::Desk }
  let(:manager) { Monadic::Utils::ProgressiveToolManager }
  let(:guard) { Monadic::Utils::ToolDispatchGuard }
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:taint) { Monadic::Utils::Privacy::Taint }
  let(:names) { MonadicSharedTools::BrowserTools::NAMES }
  let(:press) { Monadic::BrowserPress }

  after do
    words::LOCK.synchronize { words::TABLES.clear }
    taint::LOCK.synchronize { taint::CHATS.clear }
    press.clear!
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

  def tool_names(tools)
    list = tools.is_a?(Hash) ? Array(tools["function_declarations"] || tools[:function_declarations]) : Array(tools)
    list.map { |tool| guard.name_of(tool) }
  end

  describe "the group" do
    it "has the four tools, run by the module the registry names, with the caller from the server" do
      group = MonadicSharedTools::Registry::TOOL_GROUPS.fetch(:browser)
      expect(group[:tools].map { |t| t[:name] }).to eq(names)
      mod = Object.const_get(group[:module_name])
      names.each do |name|
        expect(mod.instance_method(name).parameters).to include([:key, :workbench])
      end
    end

    it "is in every app, as the app is loaded" do
      state = app_with("BrowserOfferedPlain")
      expect(tool_names(state.settings[:tools])).to include(*names)
      expect(state.settings[:imported_tool_groups].map { |g| g[:name] }).to include(:browser)
    end

    it "offers no tool that types, selects or runs a script" do
      described = MonadicSharedTools::Registry::TOOL_GROUPS.fetch(:browser)[:tools]
      params = described.flat_map { |t| t[:parameters].map { |p| p[:name] } }
      expect(params).to contain_exactly(:address, :text, :kind, :occurrence, :direction, :amount, :direction)
    end
  end

  describe "the desk" do
    it "takes browser :operate, :look and :off, and :operate by default" do
      expect(desk::VALUES[:browser]).to eq(%i[operate look off])
      expect(desk::DEFAULTS[:browser]).to eq(:operate)
      expect(desk.resolve("X", { browser: :operate })[:browser]).to eq(:operate)
      expect { desk.resolve("X", { browser: "operate" }) }.to raise_error(MonadicDSL::ConfigurationError)
    end

    it "closes the four tools for :look and :off, and leaves the look open for :look" do
      look = desk.closed_tool_names(desk::DEFAULTS.merge(browser: :look))
      expect(look).to contain_exactly(*names)
      expect(look).not_to include("look_at_workbench")
      expect(desk.closed_tool_names(desk::DEFAULTS.merge(browser: :off))).to include(*names)
      expect(desk.closed_tool_names(desk::DEFAULTS)).to be_empty
    end

    it "keeps the look of the browser for :operate" do
      expect(desk.area_allowed?(desk::DEFAULTS, Monadic::Workbench::Area::BROWSER)).to be(true)
    end
  end

  describe "the tools offered to a chat" do
    before { apps(LookApp: { browser: :look }, PlainApp: nil) }

    it "offers them where the work screen is, and not where it is not" do
      allow(Monadic::WorkScreen).to receive(:available?).and_return(true)
      expect(manager.closed_tool_names(chat_session("PlainApp"))).not_to include(*names)
      expect(manager.closed_tool_names(chat_session("LookApp"))).to include(*names)
      allow(Monadic::WorkScreen).to receive(:available?).and_return(false)
      expect(manager.closed_tool_names(chat_session("PlainApp"))).to include(*names)
    end

    it "closes them in a chat that hides words, through the work screen's sink" do
      allow(Monadic::WorkScreen).to receive(:available?).and_return(true)
      expect(manager::SINK_TOOL_GROUPS[:browser]).to eq(:work_screen)
      session = chat_session("PlainApp").tap { |s| words.start!(s).confirm!("Ada Lovelace", "PERSON") }
      expect(manager.closed_tool_names(session)).to include(*names)
      names.each { |name| expect(guard.refusal(session, "PlainApp", name)).not_to be_nil }
    end

    it "offers them to a live conversation through the same set, and refuses a call of one closed" do
      allow(Monadic::WorkScreen).to receive(:available?).and_return(true)
      host = Class.new { include WebSocketHelper }.new
      session = chat_session("PlainApp")
      host.define_singleton_method(:session) { session }
      expect(host.sts_offer_tools({ provider: "openai", tools_enabled: false }).map(&:first)).to include(*names)

      session = chat_session("LookApp")
      state = { provider: "openai", tools_enabled: false }
      expect(host.sts_offer_tools(state).map(&:first)).not_to include(*names)
      state[:offered_tool_names] = names
      call = { name: "press_in_browser", parsed_arguments: { "text" => "Next" } }
      expect(host.send(:sts_execute_tool_safely, call, state, "tab-1", session)).to start_with("❌ Unknown tool")
    end

    it "are never on the MCP server" do
      listed = Monadic::MCP::Conduit.tools.map { |t| t[:name] }
      expect(listed & names).to be_empty
      names.each { |name| expect(Monadic::MCP::Conduit.tool?(name)).to be(false) }
      mcp = Dir.glob(File.expand_path("../../../lib/monadic/mcp/**/*.rb", __dir__)).map { |f| File.read(f) }.join
      expect(mcp).not_to include("BrowserTools", "BrowserPress", *names)
    end
  end

  describe "the built-in apps" do
    before(:all) { TestAppLoader.load_all_apps }

    it "let the AI only look at the browser in interpretation" do
      built_in = Dir.glob(File.expand_path("../../../apps/**/*.mdsl", __dir__))
                    .map { |file| File.read(file)[/^app\s+"([^"]+)"/, 1].gsub(/\s+/, "") }
      looking = MonadicApp.subclasses.each_with_object([]) do |klass, all|
        settings = klass.instance_variable_get(:@settings) || {}
        name = settings[:app_name] || settings["app_name"]
        next unless built_in.include?(name)

        value = desk.for_app(nil).merge((settings[:desk] || settings["desk"] || {}).transform_keys(&:to_sym))[:browser]
        all << name unless value == :operate
      end
      expect(looking.grep_v(/\AVoiceInterpreter/)).to be_empty
      expect(looking).to include("VoiceInterpreterOpenAI")
    end
  end

  describe "the user's agreement to press a button" do
    include ToolOfferConnection

    def take(request, of = target)
      press.take(chat, request, of, tab: ToolOfferConnection::TAB, generation: @offer_generation)
    end

    let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
    let(:session) { { chat_id: chat, messages: [], parameters: {} } }
    let(:target) { press::Target.new(text: "Subscribe", kind: "button", occurrence: 1, address: "https://e.com/") }

    def offer_and_keep(request = "req_1")
      press.offer(chat_id: chat, request_id: request, target: target, tab: ToolOfferConnection::TAB, generation: @offer_generation)
      reply = { "mid" => "r1", "role" => "assistant" }
      chip = press.reply_kept(chat_id: chat, request_id: request, reply: reply)
      session[:messages] << reply
      chip
    end

    def accept_with(id, request: "req_2", offered: true, messages: nil)
      session[:messages] = messages if messages
      press.receive(session, chat_id: chat, offer_id: id, request_id: request, message: { "mid" => "u2" }, offered: offered,
                             tab: ToolOfferConnection::TAB, generation: @offer_generation)
    end

    it "belongs to the connection it was made on: one that was replaced neither makes, agrees to nor takes away an offer" do
      chip = offer_and_keep
      kept = press::STORE.find(chat)
      reconnect!
      old = { tab: ToolOfferConnection::TAB, generation: 1 }

      expect(press.offer(chat_id: chat, request_id: "req_9", target: target, **old)).to be_nil
      expect(press.receive(session, chat_id: chat, offer_id: chip["offer_id"], request_id: "req_2", message: { "mid" => "u2" },
                                    offered: true, **old)).to be_nil
      expect(press.decline(chat, session[:messages], by: old.values)).to be_nil
      expect(press::STORE.find(chat)).to equal(kept)
      expect(accept_with(chip["offer_id"])).to be_nil
      expect(session[:messages].last["browser_press"]["state"]).to eq("declined")
    end

    it "is set aside by its own id through its own connection only, and not once the user agreed to it" do
      chip = offer_and_keep
      now = [ToolOfferConnection::TAB, @offer_generation]

      other = "bp_#{'0' * 32}"
      expect(other).to match(press::ID)
      expect(press.decline(chat, session[:messages], by: now, of: now, id: other)).to be_nil
      expect(press.decline(chat, session[:messages], by: now, of: now, id: nil)).to be_nil
      expect(press.decline(chat, session[:messages], by: [ToolOfferConnection::TAB, 9], of: now, id: chip["offer_id"])).to be_nil
      expect(session[:messages].last["browser_press"]["state"]).to eq("offered")

      expect(press.decline(chat, session[:messages], by: now, of: now, id: chip["offer_id"])).not_to be_nil
      expect(press::STORE.find(chat)).to be_nil
      expect(session[:messages].last["browser_press"]["state"]).to eq("declined")

      session[:messages].clear
      chip = offer_and_keep("req_3")
      accept_with(chip["offer_id"], request: "req_4")
      expect(press.decline(chat, session[:messages], by: now, of: now, id: chip["offer_id"])).to be_nil
      expect(take("req_4")).not_to be_nil
    end

    it "is not set aside by its id through the connection that took the tab's place" do
      chip = offer_and_keep
      reconnect!
      now = [ToolOfferConnection::TAB, @offer_generation]

      expect(press.decline(chat, session[:messages], by: now, of: now, id: chip["offer_id"])).to be_nil
      expect(press::STORE.find(chat)).not_to be_nil
      expect(session[:messages].last["browser_press"]["state"]).to eq("offered")
    end

    it "is not used once the reply of its turn was cancelled or the tab connected again" do
      accept_with(offer_and_keep["offer_id"])
      cancel_reply!("req_2")
      expect(take("req_2")).to be_nil

      press.clear!
      session[:messages].clear
      accept_with(offer_and_keep["offer_id"])
      offer_reply("req_2")
      reconnect!
      expect(take("req_2")).to be_nil
      expect(press.accepted(chat, "req_2")).not_to be_nil
    end

    it "asks whether the connection is the tab's under the store's lock, and keeps an agreement a Load comes after" do
      held = []
      inner = Monadic::Consent::Connections.live
      lock = press::STORE.instance_variable_get(:@lock)
      Monadic::Consent::Connections.live = lambda do |*given, &run|
        held << lock.owned?
        inner.call(*given, &run)
      end
      accept_with(offer_and_keep["offer_id"])
      take("req_2")
      press.decline(chat, session[:messages], by: [ToolOfferConnection::TAB, 1])

      expect(held.size).to eq(4)
      expect(held).to all(be true)
      expect(session[:messages].last["browser_press"]["state"]).to eq("accepted")
    end

    it "is taken away when its chip could not be written to its connection" do
      chip = offer_and_keep
      seen = []
      expect(press.deliver(chat, chip, session[:messages]) { |tab, generation| seen << [tab, generation] }).to be true
      expect(seen).to eq([[ToolOfferConnection::TAB, 1]])
      expect(press.deliver(chat, chip, session[:messages]) { false }).to be false
      expect(press::STORE.find(chat)).to be_nil
      expect(session[:messages].last["browser_press"]["state"]).to eq("declined")
    end

    it "builds the chip and the press from one target" do
      chip = offer_and_keep
      expect(chip.slice("text", "kind", "occurrence")).to eq(target.chip)
      accept_with(chip["offer_id"])
      expect(take("req_2")).not_to be_nil
      expect(take("req_2")).to be_nil
    end

    it "is taken from the message right after the reply, with the offer's id, in a later turn, once" do
      chip = offer_and_keep
      expect(accept_with(chip["offer_id"], request: "req_1")).to be_nil

      chip = offer_and_keep
      expect(accept_with("bp_#{'f' * 32}")).to be_nil
      expect(press.accepted(chat, "req_2")).to be_nil

      chip = offer_and_keep
      expect(accept_with(chip["offer_id"], messages: session[:messages] + [{ "mid" => "other" }])).to be_nil

      chip = offer_and_keep
      expect(accept_with(chip["offer_id"], offered: false)).to be_nil

      chip = offer_and_keep
      expect(accept_with(chip["offer_id"])).not_to be_nil
    end

    it "is not taken for another control or another page" do
      chip = offer_and_keep
      accept_with(chip["offer_id"])
      other = press::Target.new(text: "Subscribe", kind: "button", occurrence: 2, address: "https://e.com/")
      moved = press::Target.new(text: "Subscribe", kind: "button", occurrence: 1, address: "https://e.com/?x=1")
      expect(take("req_2", other)).to be_nil
      expect(take("req_2", moved)).to be_nil
      expect(take("req_2")).not_to be_nil
    end

    it "is read only where the user's message is taken" do
      lib = File.expand_path("../../../lib", __dir__)
      sources = Dir.glob("#{lib}/**/*.rb").to_h { |file| [file.delete_prefix("#{lib}/"), File.read(file)] }
      expect(sources.select { |_, text| text.match?(/browser_press_accept|BrowserPress::FIELD/) }.keys)
        .to contain_exactly("monadic/browser_press.rb", "monadic/utils/websocket/streaming_handler.rb")
      expect(sources.select { |_, text| text.match?(/BrowserPress\.receive\(/) }.keys)
        .to contain_exactly("monadic/utils/websocket/streaming_handler.rb")
      expect(sources.select { |_, text| text.match?(/(?:STORE|@store)\.receive\(/) }.keys)
        .to contain_exactly("monadic/browser_press.rb", "monadic/second_opinion/offers.rb", "monadic/consent/chat_grant.rb")
      expect(sources.select { |_, text| text.match?(/(?:CodeRun|History)Consent\.receive\(/) }.keys)
        .to contain_exactly("monadic/utils/websocket/streaming_handler.rb")
      expect(sources.select { |_, text| text.match?(/BrowserPress\.take\(/) }.keys)
        .to contain_exactly("monadic/shared_tools/browser_tools.rb")
    end

    it "is kept on the page that sends it as the page sent it" do
      parsed = BooleanParser.parse_hash({ "browser_press_accept" => "bp_#{'a' * 32}", "message" => "Press it." })
      expect(parsed["browser_press_accept"]).to eq("bp_#{'a' * 32}")
    end

    describe "kept on the reply" do
      def reply_of
        session[:messages].find { |m| m["mid"] == "r1" }
      end

      it "is offered on the reply, then accepted by the chip's message" do
        chip = offer_and_keep
        expect(reply_of[press::STATE_KEY]).to eq("text" => "Subscribe", "state" => "offered")
        expect(reply_of.to_s).not_to include(chip["offer_id"])
        accept_with(chip["offer_id"])
        expect(reply_of[press::STATE_KEY]).to eq("text" => "Subscribe", "state" => "accepted")
      end

      it "is declined by any other message, and by a Reset or a reload" do
        offer_and_keep
        accept_with(nil)
        expect(reply_of[press::STATE_KEY]["state"]).to eq("declined")

        session[:messages].clear
        offer_and_keep
        press.decline(chat, session[:messages])
        expect(reply_of[press::STATE_KEY]["state"]).to eq("declined")
      end

      it "is read back from a file or the history as text and state only" do
        expect(press.clean_state({ "text" => "Subscribe", "state" => "accepted", "offer_id" => "bp_#{'a' * 32}",
                                   "address" => "https://e.com/?k=1" }))
          .to eq("text" => "Subscribe", "state" => "accepted")
        expect(press.clean_state({ "text" => "Subscribe", "state" => "accepted", "host" => "shop.example.com" }))
          .to eq("text" => "Subscribe", "state" => "accepted", "host" => "shop.example.com")
        expect(press.clean_state({ "text" => "Subscribe", "state" => "accepted", "host" => "e.com/<b>?k=1" }))
          .to eq("text" => "Subscribe", "state" => "accepted")
        expect(press.clean_state({ "text" => "Subscribe", "state" => "pressed" })).to be_nil
        expect(press.clean_state({ "text" => "x" * 201, "state" => "offered" })).to be_nil
        expect(press.clean_state({ "text" => 42, "state" => "offered" })).to be_nil
        expect(press.clean_state("offered")).to be_nil
      end

      it "goes into the history and an export, cleaned" do
        kept = { "mid" => "r1", "role" => "assistant", "text" => "Shall I?",
                 "browser_press" => { "text" => "Subscribe", "state" => "declined", "offer_id" => "bp_x" } }
        history = Monadic::History::Serializer.payload({ messages: [{ "role" => "user", "text" => "Hi" }, kept],
                                                         parameters: { "app_name" => "X" } })
        expect(history["messages"].last["browser_press"]).to eq("text" => "Subscribe", "state" => "declined")
        exported = Class.new { include WebSocketHelper }.new.send(:privacy_clean_messages, [kept])
        expect(exported.first["browser_press"]).to eq("text" => "Subscribe", "state" => "declined")
        routes = File.read(File.expand_path("../../../lib/monadic/routes/session_routes.rb", __dir__))
        expect(routes).to include("Monadic::BrowserPress.clean_state(msg[Monadic::BrowserPress::STATE_KEY])")
      end
    end
  end
end
