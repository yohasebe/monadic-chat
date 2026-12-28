# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require_relative "../../../../lib/monadic/utils/websocket"
require_relative "../../../../lib/monadic/workspace"
require_relative "../../../../lib/monadic/shared_tools/workbench_tools"

# What the chat keeps of a reply the user stopped. The real streaming
# handler and stores; the provider is played by a fake app whose steps the
# examples write.
RSpec.describe "What is kept of a stopped reply" do
  let(:host) { Class.new { include WebSocketHelper }.new }
  let(:broadcasts) { Queue.new }
  let(:queue) { Queue.new }
  let(:root) { Dir.mktmpdir }
  let(:shared) { File.join(root, "data").tap { |d| Dir.mkdir(d) } }
  let(:session) do
    { parameters: { "app_name" => "FakeApp" }, messages: [], chat_id: Monadic::Workspace::Ids.generate(:chat), _ws_generation: 1 }
  end
  let(:reached) { Queue.new }

  before do
    WebSocketHelper::Replies.reset!
    Monadic::Workspace::StoppedReplies.reset!
    [Monadic::Workbench::Board, Monadic::Workbench::Offer].each(&:reset!)
    allow(Monadic::Workbench::Store).to receive(:default).and_return(Monadic::Workbench::Store.new(File.join(root, "workbench")))
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(shared)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(root)
    allow(Monadic::History).to receive(:enabled?).and_return(false)
    allow(host).to receive(:send_or_broadcast) { |msg, *_| broadcasts << JSON.parse(msg) }
    allow(host).to receive(:initialize_token_counting).and_return(nil)
    allow(host).to receive(:sts_session_capable?).and_return(false)
    allow(host).to receive(:detect_language).and_return("en")
    allow(WebSocketHelper).to receive(:send_to_connection).and_return(true)
    Thread.current[:rack_session] = session
    Thread.current[:websocket_session_id] = "tab-1"
    WebSocketHelper.register_live_session("tab-1", session, 1)
  end

  after do
    WebSocketHelper.unregister_live_session("tab-1", 1)
    Thread.current[:rack_session] = nil
    Thread.current[:websocket_session_id] = nil
    Monadic::Workspace::Ledger.clear_unsettled!
    FileUtils.rm_rf(root)
  end

  # Starts a reply that does what the block writes (given what sends a
  # piece of the reply, and the caller its tools have) and then waits.
  def reply(&steps)
    gate = reached
    work = steps
    app = Object.new
    app.define_singleton_method(:settings) { {} }
    app.define_singleton_method(:api_request) do |_role, session, &block|
      request = Monadic::Workspace::RequestContext.current
      caller = Monadic::Workbench::Caller.new(chat_id: session[:chat_id], epoch: Monadic::Workspace::Chats.epoch(session[:chat_id]),
                                              request_id: request.request_id, session: session, tab: request.tab,
                                              generation: request.generation)
      work.call(->(text) { block.call({ "type" => "fragment", "content" => text }) }, caller)
      gate << true
      sleep
    end
    stub_const("APPS", { "FakeApp" => app })
    thread = host.send(:handle_ws_streaming, nil, { "message" => "Hi", "app_name" => "FakeApp" }, session, queue)
    expect(reached.pop(timeout: 5)).to be(true)
    thread
  end

  def put(caller, name)
    Class.new { include MonadicSharedTools::WorkbenchTools }.new.put_on_workbench(name: name, content: "x", workbench: caller)
  end

  def draw(caller, id)
    Monadic::Workbench::Draw.run(caller, shapes: [{ "id" => id, "type" => "rect", "x" => 0, "y" => 0, "w" => 50, "h" => 50 }])
  end

  def change(caller, path)
    Monadic::Workbench::Revision.keep!(caller.request_id, path, chat_id: caller.chat_id)
    File.write(File.join(shared, path), "after")
  end

  def tool_ended(caller)
    Monadic::Workbench::Unfinished.settle(caller.request_id)
  end

  def cancel(thread)
    host.send(:stop_reply_work, thread, keep: true)
    session[:messages].find { |m| m["role"] == "assistant" }
  end

  def sent(type)
    list = []
    list << broadcasts.pop until broadcasts.empty?
    list.select { |m| m["type"] == type }
  end

  def files
    Dir.glob(File.join(shared, "conversations", "*", "workbench", "*")).map { |f| File.basename(f) }
  end

  it "is the text written by then, marked, in the turn of the message it answers" do
    message = cancel(reply { |write| write.call("One. "); write.call("Two") })

    question = session[:messages].first
    expect(message).to include("text" => "One. Two", "interrupted" => true, "reply_to" => question["request_id"])
    expect(question["reply_stopped"]).to be(true)
    card = sent("html")
    expect(card.size).to eq(1)
    expect(card.first).to include("stopped" => true, "turn_number" => 1)
    expect(card.first["content"]).to include("mid" => message["mid"], "interrupted" => true)
  end

  it "is nothing when nothing was written or made" do
    expect(cancel(reply { |write| write.call(" \n") })).to be_nil
    expect(sent("html")).to be_empty
  end

  it "is nothing when something other than the user's Cancel stops it, also after a Cancel" do
    thread = reply { |write| write.call("One") }
    host.send(:stop_running_reply, thread, queue)
    expect(session[:messages].map { |m| m["role"] }).to eq(["user"])

    handle, = WebSocketHelper::Replies.open(request_id: "r", chat_id: "c", tab: "t", generation: 1)
    handle.cancel!(keep: true)
    expect(handle).to be_keep
    handle.cancel!
    expect(handle).not_to be_keep
    handle.cancel!(keep: true)
    expect(handle).not_to be_keep
  end

  it "keeps what the finished tools made and takes off what the running one began" do
    message = cancel(reply do |write, caller|
      write.call("Made one.")
      put(caller, "one.md")
      tool_ended(caller)
      put(caller, "two.md")
    end)

    expect(files).to eq(["one.md"])
    expect(message["workbench_made"]).to match([%r{/one\.md\z}])
    expect(message["workbench_shown"].map { |record| record["name"] }).to eq(["one.md"])
    expect(Dir.glob(File.join(shared, "conversations", "*", "trash", "**", "two.md"))).not_to be_empty
    desk = JSON.parse(JSON.generate(Monadic::Workbench::Board.for(session[:chat_id]).snapshot[:items]))
    expect(desk.size).to eq(1)
    expect(desk.first.to_s).to include("one.md")
  end

  it "keeps the shapes the finished tools drew and takes off those of the running one" do
    message = cancel(reply do |write, caller|
      write.call("Drawn.")
      draw(caller, "one")
      tool_ended(caller)
      draw(caller, "two")
    end)

    drawn = message["workbench_drawn"]
    expect(drawn.flat_map { |entry| entry["ids"] }).to eq(["one"])
    board = JSON.parse(File.read(File.join(shared, drawn.first["path"])))
    expect(board["shapes"].map { |shape| shape["id"] }).to eq(["one"])
  end

  it "leaves a file a finished tool changed as it is, and puts back one the running tool was changing" do
    folder = nil
    message = cancel(reply do |write, caller|
      write.call("Changed.")
      put(caller, "new.md")
      folder = Monadic::Workbench::Revision.folder_of(caller.chat_id)
      %w[a.md b.md].each { |name| File.write(File.join(shared, folder, name), "before") }
      change(caller, "#{folder}/a.md")
      tool_ended(caller)
      change(caller, "#{folder}/b.md")
    end)

    expect(%w[a.md b.md].map { |name| File.read(File.join(shared, folder, name)) }).to eq(%w[after before])
    expect(message["workbench_revisions"].map { |rev| rev["path"] }).to eq(["#{folder}/a.md"])
  end

  it "is nothing when the connection turned to another chat meanwhile" do
    thread = reply { |write| write.call("One") }
    session[:chat_id] = Monadic::Workspace::Ids.generate(:chat)
    expect(cancel(thread)).to be_nil
    expect(sent("html")).to be_empty
  end

  it "has no suffix of the app, which a finished answer has" do
    session[:parameters]["response_suffix"] = "The end."
    expect(cancel(reply { |write| write.call("One") })["text"]).to eq("One")
  end

  it "keeps its mark in the history, true only and for a reply only" do
    message = cancel(reply { |write| write.call("One") })
    kept = ->(raw) { Monadic::History::Serializer.message(raw)["interrupted"] }
    expect(kept.call(message)).to be(true)
    expect(kept.call(message.merge("interrupted" => "true"))).to be_nil
    expect(kept.call({ "role" => "user", "text" => "Hi", "interrupted" => true })).to be_nil
  end

  it "names what was made when nothing was written, and keeps nothing of a tool that did not finish" do
    message = cancel(reply { |_, caller| put(caller, "one.md"); tool_ended(caller) })
    expect(message["text"]).to eq("- `one.md`")

    session[:messages].clear
    expect(cancel(reply { |_, caller| put(caller, "two.md") })).to be_nil
    expect(files).to eq(["one.md"])
  end

  it "names a file a finished tool changed when nothing was written, and leaves it changed" do
    folder = Monadic::Workspace::Folders.ensure_for_chat!(session[:chat_id], app_name: "FakeApp")[:relative_dir]
    path = "#{folder}/work/kept.txt"
    FileUtils.mkdir_p(File.dirname(File.join(shared, path)))
    File.write(File.join(shared, path), "before")
    message = cancel(reply do |_write, caller|
      change(caller, path)
      tool_ended(caller)
    end)

    expect(message["text"]).to eq("- `kept.txt`")
    expect(File.read(File.join(shared, path))).to eq("after")
  end

  it "closes a code block that was left open" do
    expect(cancel(reply { |write| write.call("Code:\n```ruby\nputs 1") })["text"]).to eq("Code:\n```ruby\nputs 1\n```")
  end

  it "has no speech directive, whole or cut short" do
    session[:parameters]["tts_provider"] = "openai-audio"
    allow(Monadic::Utils::TtsMarkerVocabulary).to receive(:instruction_capable?).and_return(true)
    expect(cancel(reply { |write| write.call("<<TTS:Warm.>>\nHello\n\n<<TTS:Vo") })["text"]).to eq("Hello")

    session[:messages].clear
    expect(cancel(reply { |write| write.call("<<TTS:War") })).to be_nil
  end

  it "has the chat's words put back, and no placeholder cut short" do
    snapshot = Object.new
    snapshot.define_singleton_method(:restore) { |text| text.gsub("<<PERSON_1>>", "Ada") }
    allow(Monadic::Utils::Privacy::Words).to receive(:current_snapshot).and_return(snapshot)
    expect(cancel(reply { |write| write.call("<<PERSON_1>> met <<PERS") })["text"]).to eq("Ada met")
  end

  it "is the whole answer when it was made and not taken yet" do
    app = Object.new
    app.define_singleton_method(:settings) { {} }
    app.define_singleton_method(:api_request) do |*_, &_block|
      [{ "choices" => [{ "message" => { "content" => "All of it" }, "finish_reason" => "stop" }] }]
    end
    stub_const("APPS", { "FakeApp" => app })
    thread = host.send(:handle_ws_streaming, nil, { "message" => "Hi", "app_name" => "FakeApp" }, session, queue)
    wait_for_answer_made(thread)
    expect(cancel(thread)).to include("text" => "All of it", "interrupted" => true)
    host.send(:handle_ws_html, nil, {}, session, thread, queue)
    expect(session[:messages].count { |m| m["role"] == "assistant" }).to eq(1)
  end

  it "starts nothing more: no notes, no offers" do
    expect(host).not_to receive(:keep_notes)
    %i[second_opinion_of_reply browser_press_of_reply code_run_of_reply].each { |name| expect(host).not_to receive(name) }
    allow(Monadic::TurnState::Keeper).to receive(:keeping?).and_return(true)
    cancel(reply { |write| write.call("One") })
  end
end
