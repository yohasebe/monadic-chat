# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/document"
require_relative "../../../lib/monadic/utils/websocket/message_editor"

# A long text written over turns as sections: each a file made by its
# reply, put together in one document, each section as written last, and
# made again when a turn is deleted.
RSpec.describe Monadic::Workbench::Document do
  around do |example|
    Dir.mktmpdir("workbench-document-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      @data = File.realpath(@data)
      example.run
    end
  end

  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) do
    { Monadic::Workspace::Chats::SESSION_KEY => chat, _ws_generation: 1, messages: [],
      parameters: { "app_name" => "NovelWriterOpenAI" } }
  end
  let(:editor) { Class.new { include WebSocketHelper }.new }

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(t) { t == "tab-1" ? 1 : nil }
    WebSocketHelper::Replies.reset!
    Monadic::Workbench::Shown.reset!
    Monadic::Workbench::Made.reset!
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
  end

  after { Monadic::Workspace::Ledger.clear_unsettled! }

  # One reply that writes sections ([section, text] pairs) of document,
  # then ends with its message. Returns the message.
  def reply(document, *writes)
    id = Monadic::Workspace::Ids.generate(:request)
    handle, = WebSocketHelper::Replies.open(request_id: id, chat_id: chat, tab: "tab-1", generation: 1)
    handle.attach(Thread.current)
    handle.begin!
    caller = Monadic::Workbench::Caller.new(chat_id: chat, epoch: Monadic::Workspace::Chats.epoch(chat), request_id: id,
                                            session: session, tab: "tab-1", generation: 1)
    @last = writes.map do |section, text|
      described_class.write(session: session, workbench: caller, app_name: "NovelWriterOpenAI",
                            document: document, section: section, content: text)
    end
    message = { "mid" => "m#{session[:messages].size}", "role" => "assistant",
                "workbench_made" => Monadic::Workbench::Made.seal(id),
                "workbench_shown" => Monadic::Workbench::Shown.seal(id) }
    session[:messages] << message
    message
  end

  def text(path)
    File.read(File.join(@data, path))
  end

  def bodies(path)
    text(path).scan(/^###### § (\S+)\n\n(.*?)\n/m)
  end

  it "puts the sections together in the order first written, under the title, with a mark between them" do
    reply("The Long Night", ["1", "It was dark."], ["2", "It grew darker."])
    path = @last.last[:path]
    expect(path).to match(%r{\Aconversations/[^/]+/documents/the-long-night\.md\z})
    expect(text(path)).to start_with("# The Long Night\n")
    expect(bodies(path)).to eq([["1", "It was dark."], ["2", "It grew darker."]])
    expect(text(path)).to include("\n---\n")
    expect(@last.map { |r| r[:shown] }).to all(be true)
  end

  it "shows each section as the newest turn wrote it, in its first place" do
    reply("Story", ["1", "First draft."], ["2", "Second part."])
    reply("Story", ["1", "Rewritten opening."])
    expect(bodies(@last.last[:path])).to eq([["1", "Rewritten opening."], ["2", "Second part."]])
  end

  it "shows the earlier version again when the turn that rewrote a section is deleted" do
    reply("Story", ["1", "First draft."])
    rewrite = reply("Story", ["1", "Rewritten opening."], ["2", "New part."])
    path = @last.last[:path]
    session[:messages].delete(rewrite)
    expect(editor.trash_made_files(session, rewrite)).not_to be_empty
    editor.rebuild_documents(session)
    expect(bodies(path)).to eq([["1", "First draft."]])
    expect(text(path)).to start_with("# Story\n")
  end

  it "removes a document whose every section was deleted, and takes it off the work screen" do
    only = reply("Draft", ["draft", "Dear Tanaka,"])
    path = @last.first[:path]
    board = Monadic::Workbench::Board.for(chat, store: store)
    expect(board.snapshot[:items].map { |i| i[:path] }).to include(path)
    session[:messages].delete(only)
    editor.trash_made_files(session, only)
    editor.rebuild_documents(session)
    expect(File.exist?(File.join(@data, path))).to be false
    expect(board.snapshot[:items].map { |i| i[:path] }).not_to include(path)
  end

  it "lists every version of a document's sections, numbered from the oldest" do
    reply("Draft", ["draft", "First."])
    session[:messages] << { "mid" => "u", "role" => "user", "text" => "shorter" }
    reply("Draft", ["draft", "Second."])
    path = @last.first[:path]
    versions = described_class.versions(session, path)
    expect(versions.map { |v| [v["section"], v["version"]] }).to eq([["draft", 1], ["draft", 2]])
    expect(versions.map { |v| text(v["path"]) }).to eq(["First.", "Second."])
  end

  it "lists nothing for a path that is not a document of the chat" do
    reply("Draft", ["draft", "First."])
    expect(described_class.versions(session, "conversations/other/documents/draft.md")).to eq([])
    expect(described_class.versions(session, @last.first[:section_path])).to eq([])
    expect(described_class.versions({}, @last.first[:path])).to eq([])
  end

  it "leaves out a section whose file is gone" do
    first = reply("Story", ["1", "One."], ["2", "Two."])
    FileUtils.rm(File.join(@data, @last.first[:section_path]))
    expect(bodies(described_class.rebuild(described_class.folder_of(@last.first[:path]), "story",
                                          described_class.made_lists(session)))).to eq([["2", "Two."]])
    expect(first["workbench_made"].size).to eq(2)
  end

  it "keeps two documents of one chat apart" do
    reply("Story", ["1", "Story text."])
    reply("Notes", ["1", "A note."])
    folder = described_class.folder_of(@last.first[:path])
    expect(bodies(File.join(folder, "documents", "story.md"))).to eq([["1", "Story text."]])
    expect(bodies(File.join(folder, "documents", "notes.md"))).to eq([["1", "A note."]])
  end

  it "adds to the document whose file name or path is given in place of its title" do
    reply("吾輩は猫である", ["1", "One."])
    path = @last.first[:path]
    [File.basename(path), path].each_with_index do |name, i|
      reply(name, [(i + 2).to_s, "More."])
      expect(@last.first[:path]).to eq(path)
    end

    expect(described_class.titles(session)).to eq([["吾輩は猫である", path]])
    reply("other.md", ["1", "New."])
    expect(described_class.titles(session).map(&:first)).to contain_exactly("吾輩は猫である", "other.md")
  end

  it "refuses to write over a file the conversation did not write, named by its file or by its title" do
    reply("Story", ["1", "One."])
    path = File.join(described_class.folder_of(@last.first[:path]), "documents", "plan.md")
    File.write(File.join(@data, path), "# Mine\n\nMy own text.\n")

    ["plan.md", path, "Plan"].each do |name|
      expect { reply(name, ["1", "Added."]) }.to raise_error(described_class::Refused, /not written as a document/)
    end
    expect(text(path)).to eq("# Mine\n\nMy own text.\n")
    reply("Tale", ["1", "One."], ["2", "Two."])
    expect(bodies(@last.last[:path])).to eq([["1", "One."], ["2", "Two."]])
  end

  it "lists the chat's documents by title, and names one by its title on the work screen" do
    reply("吾輩は猫である", ["1", "Text."])
    reply("Notes", ["1", "A note."])
    path = @last.first[:path]

    expect(described_class.titles(session).map(&:first)).to contain_exactly("吾輩は猫である", "Notes")
    expect(described_class.titles({})).to eq([])
    expect(described_class.shown_title(path)).to eq("Notes")
    expect(described_class.shown_title(@last.first[:section_path])).to be_nil
    board = Monadic::Workbench::Board.for(chat).snapshot[:items].find { |item| item[:path] == path }
    expect(board[:title]).to eq("Notes")
  end

  it "records a line for the reply's message that opens the document at its section" do
    message = reply("Story", ["2", "Two."])
    expect(message["workbench_shown"]).to contain_exactly(include("path" => @last.first[:path], "section" => "2"))
  end

  it "names a document and a section of any language by letters, digits and hyphens only" do
    expect(described_class.slug("My Story: Part 1!", 60)).to eq("my-story-part-1")
    expect(described_class.slug("吾輩は猫である", 60)).to match(/\Ah-\h{12}\z/)
    expect(described_class.slug("../../etc", 40)).to eq("etc")
    reply("吾輩は猫である", ["第一章", "吾輩は猫である。"])
    expect(File.basename(@last.first[:section_path])).to match(/\Ah-\h{12}--h-\h{12}\.md\z/)
    expect(text(@last.first[:path])).to start_with("# 吾輩は猫である\n")
  end

  it "takes only what the chat's folder made, and refuses what is empty or without a chat" do
    expect(Monadic::Workbench::Made.clean(["../outside/a.md", "/etc/passwd", "elsewhere/x.md"])).to be_nil
    expect { described_class.write(session: session, workbench: nil, app_name: "X", document: "", section: "1", content: "x") }
      .to raise_error(described_class::Refused)
    expect { described_class.write(session: session, workbench: nil, app_name: "X", document: "S", section: "1", content: " ") }
      .to raise_error(described_class::Refused)
    expect { described_class.write(session: {}, workbench: nil, app_name: "X", document: "S", section: "1", content: "x") }
      .to raise_error(described_class::Refused, /no chat folder/)
  end

  describe "what the model is given of a goal and of where the work stands" do
    let(:injector) { Monadic::Utils::SystemPromptInjector }

    before do
      stub_const("APPS", { "NovelWriterOpenAI" => double(settings: { behavior: "facilitation" }),
                           "Led" => double(settings: { behaviors: ["facilitation"] }),
                           "Other" => double(settings: {}) })
    end

    # The text by itself: a chat that hides words is answered without it.
    def text_of(chat)
      injector.goal_document_prompt(chat)
    end

    def given(from = session)
      injector.build_injections(session: from, options: {}).find { |r| r[:name] == :goal_document }&.dig(:content)
    end

    it "gives the goal and the newest progress under the document's title, and no other section" do
      reply("Past tense in Spanish", ["goal", "Use the preterite."], ["progress", "Nothing done yet."])
      reply("Past tense in Spanish", ["progress", "Regular verbs done."])
      reply("A story", ["1", "It was dark."])

      expect(given).to include("--- goal document ---\n# Past tense in Spanish\n\n## goal\n\nUse the preterite.\n\n" \
                               "## progress\n\nRegular verbs done.\n--- end of goal document ---")
      expect(given).not_to include("Nothing done yet.", "It was dark.")
    end

    it "gives what the conversation still has after a turn is taken away" do
      reply("Fractions", ["goal", "Add fractions."], ["progress", "One step."])
      reply("Fractions", ["progress", "Two steps."])
      session[:messages].pop

      expect(given).to include("One step.")
      expect(given).not_to include("Two steps.")
    end

    it "says nothing before a goal is written, and nothing in a chat that is not led to a goal" do
      expect(given).to be_nil
      reply("Fractions", ["goal", "Add fractions."])
      expect(given(session.merge(parameters: { "app_name" => "Other" }))).to be_nil
    end

    it "says nothing to a message that works by another behavior" do
      stub_const("APPS", { "All" => double(settings: { behaviors: Monadic::Behaviors::KNOWN }) })
      reply("Fractions", ["goal", "Add fractions."])
      said = Monadic::Behaviors::KNOWN.select { |name| given(session.merge(parameters: { "app_name" => "All", "behavior" => name })) }
      expect(said).to eq(["facilitation"])
    end

    it "gives them to a message that chose to be led, and not in a chat that has no work screen" do
      reply("Fractions", ["goal", "Add fractions."])
      led = session.merge(parameters: { "app_name" => "Led", "behavior" => "facilitation" })
      expect(given(led)).to include("Add fractions.")
      expect(given(session.merge(parameters: { "app_name" => "Led" }))).to be_nil

      allow(Monadic::Utils::Privacy::Taint).to receive(:allows?).and_call_original
      allow(Monadic::Utils::Privacy::Taint).to receive(:allows?).with(led, :work_screen).and_return(false)
      expect(given(led)).to be_nil
    end

    it "gives a word of the chat's word table as its placeholder, in the text and in the path" do
      reply("Tanaka's fractions", ["goal", "Tanaka adds fractions."])
      reply("Long, by Tanaka", ["progress", "x" * (injector::GOAL_DOCUMENT_LIMIT + 1)])
      expect(given).to include("too long", "tanaka")
      long = session[:messages].pop
      expect(given).to include("Tanaka adds fractions.")

      Monadic::Utils::Privacy::Words.start!(session).confirm_all!([%w[Tanaka PERSON]])
      expect(text_of(session)).to include("adds fractions.")
      expect(text_of(session)).not_to include("Tanaka")
      session[:messages] << long
      expect(text_of(session)).to include("too long")
      expect(text_of(session).downcase).not_to include("tanaka")
    end

    it "gives nothing of a folder that is not the chat's own, named by a message read from a file" do
      reply("Fractions", ["goal", "Add fractions."])
      own = @last.last[:section_path]
      other = own.sub(%r{\Aconversations/[^/]+}, "conversations/20200101-000000_other_w_x")
      FileUtils.mkdir_p(File.dirname(File.join(@data, other)))
      File.write(File.join(@data, other.sub("--goal.md", "--progress.md")), "Another chat's progress.")
      session[:messages] << { "role" => "assistant", "workbench_made" => [File.dirname(other)] }

      expect(described_class.section_texts(session)).to include("Another chat's progress.")
      expect(given).to include("Add fractions.")
      expect(given).not_to include("Another chat's progress.")
    end

    it "gives nothing to a chat that has no folder yet, whatever its messages name" do
      reply("Fractions", ["goal", "Add fractions."])
      read_in = session.merge(Monadic::Workspace::Chats::SESSION_KEY => Monadic::Workspace::Ids.generate(:chat))

      expect(Monadic::Workspace::Folders.lookup(read_in)).to be_nil
      expect(described_class.section_texts(read_in)).to include("Add fractions.")
      expect(given(read_in)).to be_nil
    end

    it "judges the length of the text as it is sent" do
      reply("Fractions", ["goal", "Tanaka " * (injector::GOAL_DOCUMENT_LIMIT / 8)])
      expect(given).to include("--- goal document ---")

      Monadic::Utils::Privacy::Words.start!(session).confirm_all!([%w[Tanaka PERSON]])
      expect(injector.text_as_sent(session, "Tanaka ").bytesize).to be > 8
      expect(text_of(session)).to include("too long")
    end

    it "names the document instead when it is too long to give" do
      reply("Fractions", ["goal", "Add fractions."], ["progress", "x" * (injector::GOAL_DOCUMENT_LIMIT + 1)])

      expect(given).to include("too long", "#{@last.last[:path]}.")
      expect(given).not_to include("xxxx")
    end
  end
end
