# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/utils/progressive_tool_manager"
require_relative "../../../lib/monadic/adapters/base_vendor_helper"
require_relative "../../../lib/monadic/code_run_consent"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/utils/privacy/taint"
require_relative "../../../lib/monadic/utils/privacy/words"
require_relative "../../support/tool_offer_connection"

# The tools that run code in an app that offers them on request (Chat):
# a request for them asks the user instead of opening them, a request
# written in text opens nothing, and they open in a chat the user allowed.
# An app that offers them always is not asked.
RSpec.describe "Running code in a chat that offers it on request" do
  let(:manager) { Monadic::Utils::ProgressiveToolManager }
  let(:consent) { Monadic::CodeRunConsent }
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:taint) { Monadic::Utils::Privacy::Taint }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:run_tools) { %w[run_code run_bash_command check_environment lib_installer] }
  let(:entries) do
    run_tools.map { |name| { name: name, visibility: :conditional, unlock_conditions: [{ tool_request: "python_execution" }] } } +
      [{ name: "analyze_image", visibility: :conditional, unlock_conditions: [{ tool_request: "image_analysis" }] }]
  end
  let(:settings) do
    { "progressive_tools" => { always_visible: ["request_tool"], conditional: entries,
                               all_tool_names: run_tools + %w[analyze_image request_tool] } }
  end
  let(:always_settings) do
    { "progressive_tools" => { always_visible: run_tools + ["request_tool"], conditional: [],
                               all_tool_names: run_tools + ["request_tool"] } }
  end
  let(:tools) { (run_tools + %w[analyze_image request_tool]).map { |n| { "type" => "function", "function" => { "name" => n } } } }
  let(:session) { { parameters: { "app_name" => "ChatApp" }, messages: [], chat_id: chat } }

  include ToolOfferConnection

  before do
    consent.clear!
    stub_const("APPS", { "ChatApp" => Struct.new(:settings).new(settings), "RunApp" => Struct.new(:settings).new(always_settings) })
    allow(Monadic::Library::InChats).to receive(:on?).and_return(false)
    allow(Monadic::Workbench::Caller).to receive(:current)
      .and_return(Monadic::Workbench::Caller.new(chat_id: chat, request_id: "q_1", tab: ToolOfferConnection::TAB,
                                                 generation: @offer_generation))
  end

  after do
    consent.clear!
    words::LOCK.synchronize { words::TABLES.clear }
    taint::LOCK.synchronize { taint::CHATS.clear }
  end

  def offered(app = "ChatApp", app_settings = settings)
    manager.visible_tools(app_name: app, session: session, app_settings: app_settings, default_tools: tools)
           .map { |t| t["function"]["name"] }
  end

  def request(key)
    manager.handle_request_tool(session: session, app_name: "ChatApp", app_settings: settings, argument_hash: { "tool_name" => key })
  end

  it "asks the user for a request of the group or one of its tools, and opens nothing" do
    %w[python_execution run_code].each do |key|
      consent.clear!
      expect(request(key)).to include("needs the user's agreement", "button")
      expect(consent::STORE.find(chat)).not_to be_nil
      expect(offered & run_tools).to be_empty
    end
  end

  it "opens nothing for a request written in a message" do
    session[:messages] << { "role" => "assistant", "text" => 'request_tool("python_execution")' }
    expect(offered & run_tools).to be_empty
    expect(Array(session.dig(:progressive_tools, "ChatApp", :unlocked)) & run_tools).to be_empty
  end

  it "still opens other tools on request" do
    expect(request("image_analysis")).to include("Unlocked")
    expect(offered).to include("analyze_image")
  end

  it "offers them in a chat the user allowed, and in no other chat of the session" do
    consent.allow!(chat)
    expect(offered).to include(*run_tools)
    expect(request("python_execution")).not_to include("needs the user's agreement")

    session[:chat_id] = Monadic::Workspace::Ids.generate(:chat)
    expect(offered & run_tools).to be_empty
  end

  it "never allows a chat that hides words" do
    consent.allow!(chat)
    words.start!(session).confirm!("Ada Lovelace", "PERSON")
    taint.taint!(session)
    expect(consent.allowed?(chat)).to be(false)
    expect(offered & run_tools).to be_empty
    expect(consent.offer(Monadic::Workbench::Caller.current(session))).to be_nil
  end

  it "says it cannot ask when there is no connection to ask through" do
    allow(Monadic::Workbench::Caller).to receive(:current).and_return(nil)
    expect(request("python_execution")).to include("cannot be asked now")
    expect(consent::STORE.find(chat)).to be_nil
  end

  it "does not ask in an app that offers them always" do
    expect(manager.visible_tools(app_name: "RunApp", session: session, app_settings: always_settings, default_tools: tools)
                  .map { |t| t["function"]["name"] }).to include(*run_tools)
  end

  it "leaves them out of what is sent and refuses a call, however the list was made" do
    guard = Monadic::Utils::ToolDispatchGuard
    guard.record!(session, "ChatApp", tools)
    expect(manager.withheld_tool_names(session, app: "ChatApp")).to include(*run_tools)
    expect(guard.refusal(session, "ChatApp", "run_code")).to include("Unknown tool")
    expect(guard.without(tools, manager.withheld_tool_names(session, app: "ChatApp").to_a).map { |t| t["function"]["name"] } & run_tools)
      .to be_empty

    consent.allow!(chat)
    expect(manager.withheld_tool_names(session, app: "ChatApp") & run_tools).to be_empty
    expect(guard.refusal(session, "ChatApp", "run_code")).to be_nil
  end

  it "takes them out of the request sent to the provider, whatever list it was given" do
    helper = Class.new { include BaseVendorHelper }.new
    body = -> { { "tools" => tools.map(&:dup) } }

    sent = body.call
    helper.offer_tools!(sent, session, "ChatApp", provider: "openai", model: "spec-model")
    expect(sent["tools"].map { |t| t["function"]["name"] } & run_tools).to be_empty
    expect(guard_offered = Monadic::Utils::ToolDispatchGuard.offered(session, "ChatApp")).not_to include("run_code")
    expect(guard_offered).to include("analyze_image")

    consent.allow!(chat)
    sent = body.call
    helper.offer_tools!(sent, session, "ChatApp", provider: "openai", model: "spec-model")
    expect(sent["tools"].map { |t| t["function"]["name"] }).to include(*run_tools)
  end

  it "keeps at most CHATS chats allowed, the oldest going first" do
    first = Monadic::Workspace::Ids.generate(:chat)
    consent.allow!(first)
    consent::CHATS.times { consent.allow!(Monadic::Workspace::Ids.generate(:chat)) }
    expect(consent.allowed?(first)).to be(false)
    expect(consent.instance_variable_get(:@allowed).size).to eq(consent::CHATS)
  end

  it "withholds nothing in an app that offers them always" do
    expect(manager.withheld_tool_names(session, app: "RunApp") & run_tools).to be_empty
  end

  it "lists them in the menu of skills until the chat is allowed, whatever was unlocked before" do
    session[:progressive_tools] = { "ChatApp" => { unlocked: run_tools.dup, triggered_events: [], scanned_count: 0 } }
    menu = -> { manager.skill_menu(app_settings: settings, session: session, app_name: "ChatApp").join("\n") }
    expect(menu.call).to include("python_execution")
    consent.allow!(chat)
    session[:progressive_tools] = nil
    expect(menu.call).not_to include("python_execution")
  end

  it "forgets a chat it allowed" do
    consent.allow!(chat)
    consent.forget(chat)
    expect(consent.allowed?(chat)).to be(false)
  end
end
