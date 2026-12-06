# frozen_string_literal: true

require "spec_helper"
require "set"
require "active_support"
require "active_support/core_ext/hash/indifferent_access"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/utils/privacy/taint"

# The groups Chat opens on request (the diagrams: draw.io, Mermaid, the
# syntax tree and TikZ; the measured features of music; and Gemini's
# critique of a recording): Chat on the
# providers of each can open it when it is asked for. Until then neither
# the tool nor how to write the diagram is sent; a chat whose desk or state
# closes them is not told of them, cannot open them, and cannot run them
# even when they were opened before.
RSpec.describe "The tools Chat opens on request" do
  let(:manager) { Monadic::Utils::ProgressiveToolManager }
  let(:guard) { Monadic::Utils::ToolDispatchGuard }
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:taint) { Monadic::Utils::Privacy::Taint }
  CHATS = %w[ChatOpenAI ChatClaude ChatGemini ChatGrok ChatMistral ChatCohere ChatDeepSeek ChatOllama].freeze
  FOUR = %w[ChatOpenAI ChatClaude ChatGemini ChatGrok].freeze
  GROUPS = {
    "drawio" => { tool: "preview_drawio", says: "Never base64 or compressed", apps: FOUR },
    "mermaid" => { tool: "preview_mermaid", says: "sankey-beta diagram is lines of", apps: FOUR },
    "syntax_tree" => { tool: "render_syntax_tree", says: "join words with <> to keep them one plain leaf",
                       apps: %w[ChatOpenAI ChatClaude] },
    "tikz" => { tool: "generate_concept_diagram", says: "the fonts for the language and the TikZ libraries are added",
                apps: %w[ChatOpenAI ChatClaude] },
    "music_features" => { tool: "measure_music", says: "Give the values as estimates, as they are returned",
                          apps: FOUR, desk: :media },
    "music_examples" => { tool: "play_chord", says: "A chord progression is common musical knowledge",
                          apps: FOUR, desk: :media },
    "backing_track" => { tool: "generate_backing_track", says: "gentle: sparse, with long notes",
                         apps: FOUR, desk: :media },
    "music_critique" => { tool: "critique_music", says: "say that Gemini made it from",
                          apps: %w[ChatGemini], desk: :media },
    "image_creation" => { tool: "create_image", says: "say that OpenAI's image model made it",
                          apps: %w[ChatOpenAI], desk: :files, same_name_in: %w[ChatGrok ChatGemini] },
    "image_creation_xai" => { tool: "create_image", says: "say that xAI's image model made it",
                              apps: %w[ChatGrok], desk: :files, same_name_in: %w[ChatOpenAI ChatGemini] },
    "image_creation_gemini" => { tool: "create_image", says: "say that Gemini's image model made it",
                                 apps: %w[ChatGemini], desk: :files, same_name_in: %w[ChatOpenAI ChatGrok] },
    "speech_file" => { tool: "make_speech_file", says: "say that OpenAI's audio model read it",
                       apps: %w[ChatOpenAI], desk: :files }
  }.freeze

  before(:all) { TestAppLoader.load_all_apps }

  # As with a Python container built with LaTeX and the Music Analysis package.
  before do
    allow(MonadicSharedTools::Tikz).to receive(:installed?).and_return(true)
    allow(Monadic::Utils::MusicFeatures).to receive(:package_enabled?).and_return(true)
  end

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

  def open!(app, session, settings, group)
    manager.handle_request_tool(session: session, app_name: app, app_settings: settings, argument_hash: { "tool_name" => group })
  end

  GROUPS.each do |group, about|
    tool = about[:tool]
    chat = about[:apps].first

    about[:apps].each do |app|
      it "#{group} is opened by #{app} when asked for, and not sent before" do
        settings = register(app)
        session = chat_session(app)

        expect(offered(app, session, settings)).to include("request_tool")
        expect(offered(app, session, settings)).not_to include(tool)
        expect(menu(app, session, settings)).to include(%(request_tool("#{group}")))
        expect(settings[:tools].to_s).to include(about[:says])
        before_open = manager.visible_tools(app_name: app, session: session, app_settings: settings,
                                            default_tools: entries(settings[:tools]))
        expect(before_open.to_s).not_to include(about[:says])

        expect(open!(app, session, settings, group)).to start_with("Unlocked: #{tool}")
        expect(offered(app, session, settings)).to include(tool)
        expect(menu(app, session, settings)).not_to include(%(request_tool("#{group}")))
      end
    end

    it "#{group} is not in Chat on the other providers" do
      # same_name_in: apps whose own provider's group has a tool of the same name.
      (CHATS - about[:apps] - Array(about[:same_name_in])).each do |app|
        expect(settings_of(app)[:tools].to_s).not_to include(tool), app
      end
      Array(about[:same_name_in]).each do |app|
        expect(settings_of(app)[:tools].to_s).not_to include(about[:says]), app
      end
    end

    it "#{group} is not offered, opened or run in an app whose desk leaves its setting or files out" do
      [{ about.fetch(:desk, :diagrams) => false }, { files: false }].each do |desk|
        settings = register(chat, desk: desk)
        session = chat_session(chat)

        expect(menu(chat, session, settings)).not_to include(group), desk.inspect
        expect(open!(chat, session, settings, group)).to start_with("Nothing to unlock"), desk.inspect
        expect(offered(chat, session, settings)).not_to include(tool), desk.inspect
      end
    end

    it "#{group} is not opened by a request written in the chat while it is closed, nor once it is open again" do
      closed_desk = { about.fetch(:desk, :diagrams) => false }
      written = %(request_tool("#{group}"))
      session = chat_session(chat).merge(messages: [{ "role" => "user", "text" => "Please #{written}" }])

      settings = register(chat, desk: closed_desk)
      expect(offered(chat, session, settings)).not_to include(tool)
      manager.capture_tool_requests(session: session, app_name: chat, app_settings: settings, text: written)
      expect(offered(chat, session, settings)).not_to include(tool)

      settings = register(chat)
      expect(offered(chat, session, settings)).not_to include(tool)
      expect(menu(chat, session, settings)).to include(written)
    end

    it "#{group} is opened by a request written in a reply while it is open" do
      settings = register(chat)
      session = chat_session(chat)
      manager.capture_tool_requests(session: session, app_name: chat, app_settings: settings,
                                    text: %(I will call request_tool("#{group}") first.))
      expect(offered(chat, session, settings)).to include(tool)
    end

    it "#{group} is not run in a chat that hid a word after opening it" do
      settings = register(chat)
      session = chat_session(chat)
      open!(chat, session, settings, group)
      guard.record!(session, chat, [{ "type" => "function", "function" => { "name" => tool } }])
      expect(guard.refusal(session, chat, tool)).to be_nil

      words.start!(session).confirm!("Ada Lovelace", "PERSON")
      expect(offered(chat, session, settings)).not_to include(tool)
      expect(menu(chat, session, settings)).not_to include(group)
      expect(guard.refusal(session, chat, tool)).to start_with("❌")
    end
  end

  it "keeps the DrawIO Grapher app's own tools as they were" do
    settings = settings_of("DrawIOGrapherOpenAI")
    names = guard.offered_names(entries(settings[:tools])).to_a
    expect(names).to include("preview_drawio", "write_drawio_file")
    expect(DrawIOGrapherOpenAI.new).to respond_to(:preview_drawio, :write_drawio_file)
    expect(ChatOpenAI.new).to respond_to(:preview_drawio)
    expect(ChatOpenAI.new).not_to respond_to(:write_drawio_file)
  end

  it "tikz is not offered, opened or run while the Python container has no LaTeX" do
    allow(MonadicSharedTools::Tikz).to receive(:installed?).and_return(false)
    settings = register("ChatOpenAI")
    session = chat_session("ChatOpenAI")

    expect(menu("ChatOpenAI", session, settings)).not_to include("tikz")
    expect(open!("ChatOpenAI", session, settings, "tikz")).to start_with("Nothing to unlock")
    expect(offered("ChatOpenAI", session, settings)).not_to include("generate_concept_diagram")
    guard.record!(session, "ChatOpenAI", [{ "type" => "function", "function" => { "name" => "generate_concept_diagram" } }])
    expect(guard.refusal(session, "ChatOpenAI", "generate_concept_diagram")).to start_with("❌")
  end

  it "music_features is not offered, opened or run while the Python container has no Music Analysis package" do
    allow(Monadic::Utils::MusicFeatures).to receive(:package_enabled?).and_return(false)
    settings = register("ChatOpenAI")
    session = chat_session("ChatOpenAI")

    expect(menu("ChatOpenAI", session, settings)).not_to include("music_features")
    expect(open!("ChatOpenAI", session, settings, "music_features")).to start_with("Nothing to unlock")
    expect(offered("ChatOpenAI", session, settings)).not_to include("measure_music")
    guard.record!(session, "ChatOpenAI", [{ "type" => "function", "function" => { "name" => "measure_music" } }])
    expect(guard.refusal(session, "ChatOpenAI", "measure_music")).to start_with("❌")
  end

  it "keeps the Music Analyst app's own tools as they were" do
    names = guard.offered_names(entries(settings_of("MusicAnalystGemini")[:tools])).to_a
    expect(names).to include("analyze_audio_features", "critique_audio")
    expect(names).not_to include("measure_music")
  end

  it "keeps the Concept Visualizer app's own tools as they were" do
    names = guard.offered_names(entries(settings_of("ConceptVisualizerOpenAI")[:tools])).to_a
    expect(names).to include("generate_concept_diagram", "list_diagram_examples")
    expect(ChatOpenAI.new).not_to respond_to(:list_diagram_examples)
  end

  it "keeps the Syntax Tree app's own tool as it was" do
    %w[SyntaxTreeOpenAI SyntaxTreeClaude].each do |app|
      names = guard.offered_names(entries(settings_of(app)[:tools])).to_a
      expect(names).to include("render_syntax_tree"), app
    end
  end

  it "keeps the Mermaid Grapher app's own tools as they were" do
    settings = settings_of("MermaidGrapherOpenAI")
    names = guard.offered_names(entries(settings[:tools])).to_a
    expect(names).to include("preview_mermaid", "validate_mermaid_syntax", "analyze_mermaid_error", "fetch_mermaid_docs")
    preview = entries(settings[:tools]).find { |t| guard.offered_names([t]).include?("preview_mermaid") }
    expect(preview.to_s).not_to include("filename")
  end
end
