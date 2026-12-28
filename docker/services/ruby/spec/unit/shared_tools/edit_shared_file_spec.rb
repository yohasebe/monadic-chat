# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require_relative "../../../lib/monadic/workspace"
require_relative "../../../lib/monadic/workbench/put"
require_relative "../../../lib/monadic/shared_tools/file_operations"
require_relative "../../../lib/monadic/utils/websocket/message_editor"

# Changing part of a file, and what deleting the turn does to a file its
# reply wrote or changed.
RSpec.describe "Changing a file of the chat" do
  around do |example|
    Dir.mktmpdir("edit-shared-file-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      @data = File.realpath(@data)
      example.run
    end
  end

  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) { { Monadic::Workspace::Chats::SESSION_KEY => chat, messages: [], parameters: { "app_name" => "ChatOpenAI" } } }
  let(:made) { Monadic::Workbench::Made }
  let(:tools) { Class.new { include MonadicSharedTools::FileOperations }.new }
  let(:folder) { Monadic::Workspace::Folders.ensure_for_chat!(chat, app_name: "ChatOpenAI")[:relative_dir] }

  before do
    Monadic::Workbench::Board.reset!
    WebSocketHelper::Replies.reset!
    Monadic::Workbench::Shown.reset!
    made.reset!
    allow(Monadic::Workbench::Store).to receive(:default).and_return(Monadic::Workbench::Store.new(File.join(@state, "workbench")))
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
  end

  after { Monadic::Workspace::Ledger.clear_unsettled! }

  def caller_for(request_id)
    Monadic::Workbench::Caller.new(chat_id: chat, epoch: 1, request_id: request_id, session: session)
  end

  # A reply that runs what the block does with the tools, and its message.
  def turn(mid)
    request_id = Monadic::Workspace::Ids.generate(:request)
    handle, = WebSocketHelper::Replies.open(request_id: request_id, chat_id: chat, tab: "tab-1", generation: 1)
    handle.attach(Thread.current)
    handle.begin!
    yield caller_for(request_id)
    message = { "mid" => mid, "role" => "assistant", "workbench_made" => made.seal(request_id),
                made::REVISIONS_KEY => made.clean_revisions(made.seal_revisions(request_id)) }
    session[:messages] << message
    message
  end

  def delete(message)
    index = session[:messages].index(message)
    session[:messages].delete(message)
    Class.new { include WebSocketHelper }.new.trash_made_files(session, message, session[:messages][index..])
  end

  def put(path, text)
    full = File.join(@data, path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, text)
    full
  end

  def edit(path, old, new, me = caller_for("none"))
    tools.edit_file_in_shared_folder(filepath: path, old_text: old, new_text: new, workbench: me)
  end

  it "replaces the part, says where, and leaves the rest and the file's permissions" do
    file = put("#{folder}/work/run.sh", "#!/bin/sh\r\necho one\r\necho two\n")
    File.chmod(0o755, file)
    result = edit("run.sh", "echo two", "echo 二")
    expect(result).to include(success: true, saved_as: "#{folder}/work/run.sh", line: 3, lines: 3)
    expect(File.read(file)).to eq("#!/bin/sh\r\necho one\r\necho 二\n")
    expect(File.stat(file).mode & 0o777).to eq(0o755)
    expect(edit("run.sh", "echo one\r\n", "")).to include(success: true)
    expect(File.read(file)).to eq("#!/bin/sh\r\necho 二\n")
  end

  it "takes a number for the text it is written as" do
    file = put("#{folder}/work/a.txt", "x = 42")
    expect(edit("a.txt", 42, 43)).to include(success: true, line: 1)
    expect(File.read(file)).to eq("x = 43")
  end

  it "changes nothing when the part is not there, or is there more than once" do
    file = put("#{folder}/work/a.txt", "same\nsame\n")
    expect(edit("a.txt", "same", "x")).to include(success: false, error: /more than once/)
    expect(edit("a.txt", "other", "x")).to include(success: false, error: /not found/)
    expect(edit("a.txt", "", "x")).to include(success: false)
    expect(edit("gone.txt", "a", "b")).to include(success: false, error: "File not found")
    expect(File.read(file)).to eq("same\nsame\n")
  end

  it "changes a copy of a file of the user's own, and the copy after that" do
    mine = put("notes/plan.md", "one two")
    first = edit("/monadic/data/notes/plan.md", "one", "1")
    expect(first).to include(success: true, saved_as: "#{folder}/work/notes/plan.md", copied_from: "notes/plan.md")
    expect(edit("/monadic/data/notes/plan.md", "two", "2")).to include(success: true)
    expect(File.read(File.join(@data, folder, "work/notes/plan.md"))).to eq("1 2")
    expect(File.read(mine)).to eq("one two")
  end

  it "changes nothing of another chat, of what the user attached, or of the kept copies" do
    other = Monadic::Workspace::Folders.ensure_for_chat!(Monadic::Workspace::Ids.generate(:chat), app_name: "ChatOpenAI")[:relative_dir]
    ["#{other}/work/a.txt", "#{folder}/inputs/a.txt", "#{folder}/revisions/x/a.txt", "#{folder}/trash/x/a.txt",
     "#{folder}/auto_forge/loose.txt"].each do |path|
      file = put(path, "text")
      expect(edit(path, "text", "changed")).to include(success: false), path
      expect(File.read(file)).to eq("text")
    end
    expect(edit("../outside.txt", "a", "b")).to include(success: false)
  end

  it "follows no link, and changes no file with a second name or that is not text" do
    secret = put("secret.txt", "text")
    FileUtils.mkdir_p(File.join(@data, folder, "work"))
    File.symlink(secret, File.join(@data, folder, "work/link.txt"))
    File.link(secret, File.join(@data, folder, "work/hard.txt"))
    put("#{folder}/work/bytes.bin", "text\0")
    %w[link.txt hard.txt bytes.bin].each { |name| expect(edit(name, "text", "x")).to include(success: false), name }
    expect(File.read(secret)).to eq("text")
  end

  it "puts back what a deleted turn changed, by part, by overwriting or by adding" do
    file = put("#{folder}/work/a.txt", "one")
    [->(me) { edit("a.txt", "one", "two", me) },
     ->(me) { tools.write_file_to_shared_folder(filepath: "a.txt", content: "two", workbench: me) },
     ->(me) { tools.write_file_to_shared_folder(filepath: "a.txt", content: " two", mode: "append", workbench: me) }].each_with_index do |change, i|
      message = turn("m#{i}") { |me| change.call(me) }
      expect(File.read(file)).to include("two")
      delete(message)
      expect(File.read(file)).to eq("one")
    end
  end

  it "takes a file to the trash with the turn that made it, also when that turn changed it again" do
    message = turn("m1") do |me|
      tools.write_file_to_shared_folder(filepath: "new.txt", content: "one", workbench: me)
      edit("new.txt", "one", "two", me)
    end
    expect(message[made::REVISIONS_KEY].to_a).to eq([])
    delete(message)
    expect(File.exist?(File.join(@data, folder, "work/new.txt"))).to be(false)
    expect(Dir.glob(File.join(@data, folder, "trash/**/new.txt")).map { |f| File.read(f) }).to eq(["two"])
  end

  it "keeps a project whole, so that a change of its file and one of the project go back as one" do
    page = put("#{folder}/auto_forge/App_20260101_000000/index.html", "<p>one</p>")
    project = "#{folder}/auto_forge/App_20260101_000000"
    message = turn("m1") do |me|
      expect(edit("#{project}/index.html", "one", "two", me)).to include(success: true)
      Monadic::Workbench::Revision.keep!(me.request_id, project, chat_id: chat)
      File.write(page, "<p>three</p>")
    end
    expect(message[made::REVISIONS_KEY].map { |rev| rev["path"] }).to eq([project])
    delete(message)
    expect(File.read(page)).to eq("<p>one</p>")
  end

  it "changes nothing it cannot keep, and lets go of what it kept when the write fails" do
    file = put("#{folder}/work/a.txt", "one")
    message = turn("m1") do |me|
      allow(Monadic::Workbench::Revision).to receive(:copy_tree).and_return(false)
      expect(edit("a.txt", "one", "two", me)).to include(success: false)
      expect(tools.write_file_to_shared_folder(filepath: "a.txt", content: "two", workbench: me)).to include(success: false)
      allow(Monadic::Workbench::Revision).to receive(:copy_tree).and_call_original
      allow(Monadic::Utils::SharedPathGuard).to receive(:write_file!).and_raise(Errno::ENOSPC)
      expect(edit("a.txt", "one", "two", me)).to include(success: false, error: "Not enough disk space")
      expect(tools.write_file_to_shared_folder(filepath: "new.txt", content: "x", workbench: me)).to include(success: false)
    end
    expect(message).to include("workbench_made" => [], made::REVISIONS_KEY => nil)
    expect(Dir.glob(File.join(@data, folder, "revisions/**/a.txt"))).to eq([])
    expect(File.read(file)).to eq("one")
  end

  it "writes nothing for a reply that was stopped" do
    file = put("#{folder}/work/a.txt", "one")
    turn("m1") do |me|
      WebSocketHelper::Replies.find(me.request_id).cancel!
      expect(edit("a.txt", "one", "two", me)).to include(success: false)
      expect(tools.write_file_to_shared_folder(filepath: "new.txt", content: "x", workbench: me)).to include(success: false)
    end
    expect(File.read(file)).to eq("one")
    expect(File.exist?(File.join(@data, folder, "work/new.txt"))).to be(false)
  end

  it "leaves the file as it is when what was kept of it is gone" do
    file = put("#{folder}/work/a.txt", "one")
    message = turn("m1") { |me| edit("a.txt", "one", "two", me) }
    FileUtils.rm_rf(File.join(@data, folder, "revisions"))
    delete(message)
    expect(File.read(file)).to eq("two")
  end

  it "still puts back a later reply's change when what was kept for an earlier one is gone" do
    file = put("#{folder}/work/a.txt", "one")
    first = turn("m1") { |me| edit("a.txt", "one", "two", me) }
    second = turn("m2") { |me| edit("a.txt", "two", "three", me) }
    FileUtils.rm(File.join(@data, first[made::REVISIONS_KEY].first["before"]))
    delete(first)
    expect(File.read(file)).to eq("three")
    delete(second)
    expect(File.read(file)).to eq("two")
  end

  it "leaves the file as it is when what was kept of it cannot be put back" do
    file = put("#{folder}/work/a.txt", "one")
    message = turn("m1") { |me| edit("a.txt", "one", "two", me) }
    allow(Monadic::Workbench::TurnTrash).to receive(:put_back).and_return(false)
    delete(message)
    expect(File.read(file)).to eq("two")
  end

  it "does not write over or add to a file that has another name elsewhere" do
    other = put("elsewhere.txt", "mine")
    FileUtils.mkdir_p(File.join(@data, folder, "work"))
    File.link(other, File.join(@data, folder, "work/a.txt"))
    turn("m1") do |me|
      %w[write append].each do |mode|
        expect(tools.write_file_to_shared_folder(filepath: "a.txt", content: "x", mode: mode, workbench: me)).to include(success: false)
      end
    end
    expect(File.read(other)).to eq("mine")
  end

  it "keeps nothing when the part to change was not found" do
    put("#{folder}/work/a.txt", "one")
    message = turn("m1") { |me| edit("a.txt", "none", "two", me) }
    expect(message[made::REVISIONS_KEY].to_a).to eq([])
  end
end
