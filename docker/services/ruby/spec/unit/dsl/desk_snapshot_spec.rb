# frozen_string_literal: true

require "spec_helper"
require "digest"
require "json"
require "yaml"
require "active_support"
require "active_support/core_ext/hash/indifferent_access"
require "tmpdir"
require "fileutils"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/utils/privacy/taint"

# What every built-in app offers the model of the work screen, as each
# provider's request holds it: the tools of its definition, the tools left
# after the request's filter (a clean chat, a chat that hides words, a model
# that takes no images), the system prompt, the work screen observation of a
# fixed desk, and a live conversation's tools and instructions. Compared with
# the snapshot in spec/fixtures/desk_snapshot.yml.
#
# Write the snapshot again with DESK_SNAPSHOT_WRITE=1.
RSpec.describe "What each app offers the model of the work screen" do
  let(:snapshot_path) { File.expand_path("../../fixtures/desk_snapshot.yml", __dir__) }

  around do |example|
    Dir.mktmpdir("desk-snapshot") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      @data = File.realpath(@data)
      example.run
    end
  end

  let(:words) { Monadic::Utils::Privacy::Words }
  let(:taint) { Monadic::Utils::Privacy::Taint }
  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }

  before(:all) { TestAppLoader.load_all_apps }

  # The built-in apps as the server registers them (each class's settings,
  # read with either kind of key), whatever other specs did to APPS.
  def registered_apps
    names = built_in_apps
    MonadicApp.subclasses.each_with_object({}) do |klass, apps|
      settings = klass.instance_variable_get(:@settings) || {}
      name = settings[:app_name] || settings["app_name"]
      next unless names.include?(name)

      app = klass.new
      app.settings = ActiveSupport::HashWithIndifferentAccess.new(settings)
      apps[name] = app
    end
  end

  before do
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::ContainerDependencies).to receive(:container_running?).and_return(false)
    allow(Monadic::Library::InChats).to receive(:on?).and_return(false)
    allow(Monadic::WebSearchSetting).to receive(:on?).and_return(false)
    allow(Monadic::WikipediaSetting).to receive(:on?).and_return(true)
    # As with a Python container built with LaTeX and the Music Analysis package.
    allow(MonadicSharedTools::Tikz).to receive(:installed?).and_return(true)
    allow(Monadic::Utils::MusicFeatures).to receive(:package_enabled?).and_return(true)
    # As in the Ruby container, where the work screen and the browser's tools are.
    allow(Monadic::WorkScreen).to receive(:available?).and_return(true)
    @live = Monadic::Workbench::Board.live
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(tab) { tab == "tab-1" ? 1 : nil }
  end

  after do
    Monadic::Workbench::Board.live = @live
    words::LOCK.synchronize { words::TABLES.clear }
    taint::LOCK.synchronize { taint::CHATS.clear }
  end

  def digest(value)
    Digest::SHA256.hexdigest(value.is_a?(String) ? value : JSON.generate(value))
  end

  def setting(settings, key)
    settings[key] || settings[key.to_s]
  end

  # Tool names in order, in every provider's shape.
  def names(tools)
    list = tools.is_a?(Hash) ? [tools] : Array(tools)
    list.flat_map do |entry|
      next [] unless entry.is_a?(Hash)

      decls = entry["function_declarations"] || entry[:function_declarations] ||
              entry["functionDeclarations"] || entry[:functionDeclarations]
      (decls ? Array(decls) : [entry]).map { |e| Monadic::Utils::ToolDispatchGuard.name_of(e) }
    end
  end

  def chat_session(app)
    { chat_id: Monadic::Workspace::Ids.generate(:chat), messages: [], parameters: { "app_name" => app } }
  end

  def hiding_session(app)
    chat_session(app).tap { |session| words.start!(session).confirm!("Ada Lovelace", "PERSON") }
  end

  def offered(app, session, model)
    settings = APPS[app].settings
    tools = setting(settings, :tools)
    return nil if tools.nil?

    provider = setting(settings, :provider).to_s.downcase
    body = { "tools" => JSON.parse(JSON.generate(tools.is_a?(Hash) ? [tools] : tools)) }
    APPS[app].send(:offer_tools!, body, session, app, provider: provider, model: model)
    names(body["tools"])
  end

  def system_prompt(app)
    settings = APPS[app].settings
    base = setting(settings, :initial_prompt).to_s
    Monadic::Utils::SystemPromptInjector.augment(base_prompt: base, session: { parameters: { "app_name" => app } },
                                                 options: {})
  end

  # A desk with a text file, a whiteboard and a browser on it and a file
  # put away; ids are numbered in the order they are told.
  def observation(app)
    chat = Monadic::Workspace::Ids.generate(:chat)
    board = Monadic::Workbench::Board.for(chat, store: store)
    epoch = Monadic::Workspace::Chats.epoch(chat)
    origin = { actor: :user, source: :panel, tab: "tab-1", generation: 1 }
    { "notes.txt" => "one\ntwo\n", "sketch.wb.json" => JSON.generate({ "shapes" => [] }), "old.md" => "# Old\n" }
      .each { |name, text| File.write(File.join(@data, name), text) }
    board.add_file(path: "old.md", origin: origin, epoch: epoch)
    old = board.snapshot[:items].first
    board.move(item_id: old[:id] || old["id"], to: "stash", origin: origin, epoch: epoch)
    board.add_file(path: "sketch.wb.json", origin: origin, epoch: epoch)
    board.add_browser(instance: "spec-browser", origin: origin, epoch: epoch)
    board.add_file(path: "notes.txt", origin: origin, epoch: epoch)
    text = observe(app, chat)&.render
    return nil unless text

    ids = {}
    text.gsub(/i_[0-9a-f]{20}/) { |id| ids[id] ||= "item-#{ids.size + 1}" }
  end

  def observe(app, chat)
    Monadic::Workbench::Observation.for_request(chat_id: chat, tab: "tab-1", generation: 1, request_id: "r_1",
                                                reported: nil, desk: Monadic::Workbench::Desk.for_app(app),
                                                tools: Monadic::Workbench::Desk.offered_file_tools(chat_session(app)))
  end

  def live_host(session)
    Class.new { include WebSocketHelper }.new.tap { |host| host.define_singleton_method(:session) { session } }
  end

  def live(app)
    host = live_host(chat_session(app))
    hiding = live_host(hiding_session(app))
    %w[openai gemini grok].product([true, false]).to_h do |provider, on|
      state = { provider: provider, tools_enabled: on }
      tools = host.sts_offer_tools(state).map(&:first)
      ["#{provider}/#{on ? 'tools' : 'no_tools'}",
       { "tools" => tools, "instructions" => digest(host.sts_append_tools_guidance("", state)),
         "hiding_words" => hiding.sts_offer_tools(state.dup).map(&:first) }]
    end
  end

  # The apps of the MDSL files that ship.
  def built_in_apps
    Dir.glob(File.expand_path("../../../apps/**/*.mdsl", __dir__))
       .map { |file| File.read(file)[/^app\s+"([^"]+)"/, 1].gsub(/\s+/, "") }
  end

  def snapshot
    stub_const("APPS", registered_apps)
    APPS.keys.sort.to_h do |app|
      settings = APPS[app].settings
      tools = setting(settings, :tools)
      model = setting(settings, :model).to_s
      entry = {
        "tools" => tools.nil? ? nil : names(tools),
        "definitions" => digest(tools),
        "offered" => offered(app, chat_session(app), model),
        "offered_hiding_words" => offered(app, hiding_session(app), model),
        "offered_without_images" => offered(app, chat_session(app), "spec-model-without-images"),
        "system_prompt" => digest(system_prompt(app)),
        "observation" => observation(app)&.then { |text| digest(text) },
        "live" => live(app)
      }
      [app, entry]
    end
  end

  it "keeps the tools that make something from a live session of a chat that hides words" do
    stub_const("APPS", registered_apps)
    making = WebSocketHelper::STS_APP_MAKING_GROUPS.flat_map do |group|
      MonadicSharedTools::Registry.tools_for(group).map { |tool| tool.name.to_s }
    end
    %w[LiveConversationOpenAI LiveConversationGemini LiveConversationGrok].each do |app|
      provider = setting(APPS[app].settings, :provider).to_s.downcase.sub("xai", "grok")
      state = { provider: provider, tools_enabled: true }
      expect(live_host(chat_session(app)).sts_offer_tools(state.dup).map(&:first) & making).not_to be_empty, app

      session = hiding_session(app)
      host = live_host(session)
      expect(host.sts_offer_tools(state).map(&:first) & making).to be_empty, app
      # A name the session was offered before the words were hidden is not run.
      state[:offered_tool_names] = making
      making.each do |name|
        call = { name: name, parsed_arguments: {}, request_id: "r_turn" }
        expect(host.send(:sts_execute_tool_safely, call, state, "tab-1", session)).to eq("❌ Unknown tool: #{name}")
      end
    end
  end

  it "offers the work screen's tools and a page fetched from the web in a live session, not in a chat that hides words" do
    stub_const("APPS", registered_apps)
    opened = %w[show_on_workbench put_away_on_workbench find_on_workbench fetch_web_content]
    offered = lambda do |session, app|
      provider = setting(APPS[app].settings, :provider).to_s.downcase.sub("xai", "grok")
      live_host(session).sts_offer_tools({ provider: provider, tools_enabled: true }).map(&:first)
    end
    %w[ChatOpenAI ChatGemini ChatGrok].each do |app|
      names = offered.call(chat_session(app), app)
      expect(names).to include("show_on_workbench", "put_away_on_workbench", "find_on_workbench"), app
      expect(names).not_to include("tavily_search", "tavily_fetch"), app
      expect(offered.call(hiding_session(app), app) & opened).to be_empty, app
    end
  end

  it "tells the AI of the desk's file tools exactly as its requests offer them" do
    stub_const("APPS", registered_apps)
    APPS.each_key do |app|
      model = setting(APPS[app].settings, :model).to_s
      [chat_session(app), hiding_session(app)].each do |session|
        session[:parameters]["model"] = model
        expect(Monadic::Workbench::Desk.offered_file_tools(session))
          .to match_array(offered(app, session, model).to_a & Monadic::Workbench::Desk::FILE_TOOLS), app
      end
    end
  end

  it "stays as the snapshot for every app and provider" do
    current = snapshot
    if ENV["DESK_SNAPSHOT_WRITE"] == "1"
      File.write(snapshot_path, current.to_yaml)
      skip "the snapshot was written"
    end

    expected = YAML.safe_load(File.read(snapshot_path))
    expect(current.keys).to eq(expected.keys)
    current.each do |app, entry|
      differing = entry.keys.reject { |key| entry[key] == expected[app][key] }
      expect(differing).to be_empty, "#{app} differs from the snapshot in #{differing.join(', ')}"
    end
  end
end
