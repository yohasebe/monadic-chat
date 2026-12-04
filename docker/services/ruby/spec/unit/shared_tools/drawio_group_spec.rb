# frozen_string_literal: true

require "spec_helper"
require "set"
require "active_support"
require "active_support/core_ext/hash/indifferent_access"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/utils/privacy/taint"

# The draw.io group: Chat on OpenAI, Claude, Gemini and Grok can open it
# when a diagram is asked for. Until then neither the tool nor how to write
# the XML is sent; a chat whose desk or state closes it is not told of it,
# cannot open it, and cannot run it even when it was opened before.
RSpec.describe "The draw.io diagram tool in Chat" do
  let(:manager) { Monadic::Utils::ProgressiveToolManager }
  let(:guard) { Monadic::Utils::ToolDispatchGuard }
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:taint) { Monadic::Utils::Privacy::Taint }
  let(:tool) { "preview_drawio" }

  before(:all) { TestAppLoader.load_all_apps }

  after do
    words::LOCK.synchronize { words::TABLES.clear }
    taint::LOCK.synchronize { taint::CHATS.clear }
  end

  def settings_of(app_name)
    klass = MonadicApp.subclasses.find do |k|
      s = k.instance_variable_get(:@settings) || {}
      (s[:app_name] || s["app_name"]) == app_name
    end
    ActiveSupport::HashWithIndifferentAccess.new(klass.instance_variable_get(:@settings))
  end

  def register(app_name, **more)
    settings = settings_of(app_name).merge(more)
    stub_const("APPS", { app_name => Struct.new(:settings).new(settings) })
    settings
  end

  def chat_session(app)
    { chat_id: Monadic::Workspace::Ids.generate(:chat), messages: [], parameters: { "app_name" => app } }
  end

  def entries(tools)
    tools.is_a?(Hash) ? Array(tools["function_declarations"] || tools[:function_declarations]) : Array(tools)
  end

  def offered(app, session, settings)
    guard.offered_names(manager.visible_tools(app_name: app, session: session, app_settings: settings,
                                              default_tools: entries(settings[:tools]))).to_a
  end

  def menu(app, session, settings)
    manager.skill_menu(app_settings: settings, session: session, app_name: app).join("\n")
  end

  def open!(app, session, settings)
    manager.handle_request_tool(session: session, app_name: app, app_settings: settings, argument_hash: { "tool_name" => "drawio" })
  end

  %w[ChatOpenAI ChatClaude ChatGemini ChatGrok].each do |app|
    it "is opened by #{app} when asked for, and not sent before" do
      settings = register(app)
      session = chat_session(app)

      expect(offered(app, session, settings)).to include("request_tool")
      expect(offered(app, session, settings)).not_to include(tool)
      expect(menu(app, session, settings)).to include('request_tool("drawio")')
      expect(settings[:tools].to_s).to include("Never base64 or compressed")
      before_open = manager.visible_tools(app_name: app, session: session, app_settings: settings,
                                          default_tools: entries(settings[:tools]))
      expect(before_open.to_s).not_to include("Never base64 or compressed")

      expect(open!(app, session, settings)).to start_with("Unlocked: #{tool}")
      expect(offered(app, session, settings)).to include(tool)
      expect(menu(app, session, settings)).not_to include("drawio")
    end
  end

  it "is not in Chat on the other providers" do
    %w[ChatMistral ChatCohere ChatDeepSeek ChatOllama].each do |app|
      expect(settings_of(app)[:tools].to_s).not_to include(tool), app
    end
  end

  it "is not offered, opened or run in an app whose desk leaves diagrams or files out" do
    [{ diagrams: false }, { files: false }].each do |desk|
      settings = register("ChatOpenAI", desk: desk)
      session = chat_session("ChatOpenAI")

      expect(menu("ChatOpenAI", session, settings)).not_to include("drawio"), desk.inspect
      expect(open!("ChatOpenAI", session, settings)).to start_with("Nothing to unlock"), desk.inspect
      expect(offered("ChatOpenAI", session, settings)).not_to include(tool), desk.inspect
    end
  end

  it "is not run in a chat that hid a word after opening it" do
    settings = register("ChatOpenAI")
    session = chat_session("ChatOpenAI")
    open!("ChatOpenAI", session, settings)
    guard.record!(session, "ChatOpenAI", [{ "type" => "function", "function" => { "name" => tool } }])
    expect(guard.refusal(session, "ChatOpenAI", tool)).to be_nil

    words.start!(session).confirm!("Ada Lovelace", "PERSON")
    expect(offered("ChatOpenAI", session, settings)).not_to include(tool)
    expect(menu("ChatOpenAI", session, settings)).not_to include("drawio")
    expect(guard.refusal(session, "ChatOpenAI", tool)).to start_with("❌")
  end

  it "keeps the DrawIO Grapher app's own tools as they were" do
    settings = settings_of("DrawIOGrapherOpenAI")
    names = guard.offered_names(entries(settings[:tools])).to_a
    expect(names).to include(tool, "write_drawio_file")
    expect(DrawIOGrapherOpenAI.new).to respond_to(:preview_drawio, :write_drawio_file)
    expect(ChatOpenAI.new).to respond_to(:preview_drawio)
    expect(ChatOpenAI.new).not_to respond_to(:write_drawio_file)
  end
end
