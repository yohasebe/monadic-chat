# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/channel"
require_relative "../../../lib/monadic/workbench/observation"
require_relative "../../../lib/monadic/workbench/retention"
require_relative "../../../lib/monadic/shared_tools/workbench_tools"
require_relative "../../../lib/monadic/utils/websocket/reply_handle"

# Where a file goes by the turn it is of: the reply running, the last turn
# that placed files, one that ended before it, or a newer one.
RSpec.describe "The turn a file placed on the work screen is of" do
  around do |example|
    Dir.mktmpdir("turn-order-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      example.run
    end
  end

  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(tab) { tab == "tab-1" ? 1 : nil }
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
  end

  after { Monadic::Workbench::Board.reset! }

  def board
    Monadic::Workbench::Board.for(chat, store: store)
  end

  def request
    Monadic::Workspace::Ids.generate(:request)
  end

  # Reads the board again from its manifest, as after a restart.
  def restart
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(tab) { tab == "tab-1" ? 1 : nil }
  end

  def add(name, origin)
    File.write(File.join(@data, name), name)
    board.add_file(path: name, origin: origin, epoch: Monadic::Workspace::Chats.epoch(chat)).first
  end

  def place(name, of:)
    add(name, { actor: "agent", source: "tool", request_id: of, tab: "tab-1", generation: 1 })
  end

  def user_places(name)
    add(name, { actor: :user, source: :panel, tab: "tab-1", generation: 1 })
  end

  # A reply to a message, with the files it places.
  def reply(*names, id: request)
    Monadic::Workbench::Board.begin_reply(chat, id)
    names.each { |name| place(name, of: id) }
    Monadic::Workbench::Board.end_reply(id)
    id
  end

  # A turn of a voice conversation, or a work of a live one: no reply opens
  # on the board, only the request's handle.
  def voice(id = request)
    [id, WebSocketHelper::Replies.open(request_id: id, chat_id: chat, tab: "tab-1", generation: 1).first]
  end

  def places
    board.snapshot[:items].to_h { |item| [item[:name], item[:place]] }
  end

  def owner
    board.snapshot[:layers]
  end

  it "puts away a late file of a reply that ended before the last one that placed files, also after a restart" do
    a = reply("a1.txt")
    reply("b.txt")
    place("a2.txt", of: a)
    expect(places).to eq("a1.txt" => "stash", "b.txt" => "latest", "a2.txt" => "stash")
    restart
    place("a3.txt", of: a)
    expect(places).to include("b.txt" => "latest", "a3.txt" => "stash")
  end

  it "keeps a late file out of the reply that runs now" do
    a = reply("a1.txt")
    b = request
    Monadic::Workbench::Board.begin_reply(chat, b)
    place("a2.txt", of: a)
    expect(places).to eq("a1.txt" => "latest", "a2.txt" => "latest")
    Monadic::Workbench::Board.end_reply(b)
    expect(places).to eq("a1.txt" => "latest", "a2.txt" => "latest")

    reply("c.txt")
    d = request
    Monadic::Workbench::Board.begin_reply(chat, d)
    place("d.txt", of: d)
    place("a3.txt", of: a)
    expect(places).to include("c.txt" => "latest", "d.txt" => "current", "a3.txt" => "stash")
  end

  it "makes a late first file Latest while no later turn placed any" do
    user_places("mine.txt")
    a = reply
    reply
    place("a.txt", of: a)
    expect(places).to eq("mine.txt" => "stash", "a.txt" => "latest")
    # One that ended later than that turn, and placed none until now.
    later = reply
    place("later.txt", of: later)
    expect(places).to include("a.txt" => "stash", "later.txt" => "latest")
  end

  it "goes by when the turns ended, not by when their files came" do
    a = reply
    c = reply
    place("a.txt", of: a)
    place("c.txt", of: c)
    expect(places).to eq("a.txt" => "stash", "c.txt" => "latest")
  end

  it "tells the user's turn from the reply's, which share a request" do
    a = request
    user_places("mine.txt")
    Monadic::Workbench::Board.begin_reply(chat, a)
    expect(owner).to eq("latest" => "user")
    Monadic::Workbench::Board.end_reply(a)
    place("late.txt", of: a)
    expect(places).to eq("mine.txt" => "stash", "late.txt" => "latest")
    # The user's next file is a newer turn's.
    user_places("next.txt")
    b = request
    Monadic::Workbench::Board.begin_reply(chat, b)
    place("later.txt", of: a)
    expect(places).to include("next.txt" => "latest", "later.txt" => "stash")
  end

  it "makes what each voice turn places the new Latest, from its first file on" do
    reply("before.txt")
    first, handle = voice
    place("v1.txt", of: first)
    place("v2.txt", of: first)
    expect(places).to eq("before.txt" => "stash", "v1.txt" => "latest", "v2.txt" => "latest")
    handle.end!
    second, = voice
    place("v3.txt", of: second)
    expect(places).to eq("before.txt" => "stash", "v1.txt" => "stash", "v2.txt" => "stash", "v3.txt" => "latest")
    # The first ended before the second placed.
    place("v4.txt", of: first)
    expect(places).to include("v3.txt" => "latest", "v4.txt" => "stash")
  end

  it "ends a voice turn whose end cannot be kept" do
    id, handle = voice
    place("v1.txt", of: id)
    allow(store).to receive(:save).and_raise(Errno::ENOSPC)
    expect { handle.end! }.not_to raise_error
    expect(handle).to be_ended
  end

  it "makes what a live work still running places the new Latest, whichever began first" do
    first, = voice
    second, handle = voice
    place("second.txt", of: second)
    handle.end!
    place("first.txt", of: first)
    expect(places).to eq("second.txt" => "stash", "first.txt" => "latest")
  end

  it "knows the order of the replies that ended before the chat had a board" do
    a = reply
    expect(Monadic::Workbench::Board.existing(chat)).to be_nil
    b = request
    Monadic::Workbench::Board.begin_reply(chat, b)
    place("b.txt", of: b)
    Monadic::Workbench::Board.end_reply(b)
    place("a.txt", of: a)
    expect(places).to eq("b.txt" => "latest", "a.txt" => "stash")
  end

  it "keeps the order of a bounded number of turns" do
    stub_const("Monadic::Workbench::Board::TURN_LIMIT", 3)
    ids = Array.new(5) { reply }
    user_places("mine.txt")
    reply
    expect(store.load(chat)["ended_turns"].size).to be <= 3
    expect(store.load(chat)["ended_turns"]).not_to have_key(ids.first)
  end

  it "takes any number of late files into the drawer" do
    a = reply
    reply("b.txt")
    names = (0..Monadic::Workbench::Board::NOW_LIMIT).map { |i| "late#{i}.txt" }
    names.each { |name| place(name, of: a) }
    expect(places.values_at(*names).uniq).to eq(["stash"])
  end

  it "leaves the user's selection for a file that goes to the drawer, and tells the AI where it went" do
    a = reply
    b = reply("b.txt")
    shown = board.snapshot[:items].find { |item| item[:name] == "b.txt" }
    board.select(tab: "tab-1", generation: 1, item_id: shown[:id])
    File.write(File.join(@data, "late.txt"), "late")
    caller = lambda do |id|
      Monadic::Workbench::Caller.new(chat_id: chat, epoch: Monadic::Workspace::Chats.epoch(chat), request_id: id,
                                     session: { chat_id: chat }, tab: "tab-1", generation: 1)
    end
    allow(Monadic::Workbench::Channel).to receive(:changed)
    said = JSON.parse(MonadicSharedTools::WorkbenchTools.show_file("late.txt", caller.call(a)))
    expect(said["status"]).to eq("put_away")
    expect(board.selected_at(tab: "tab-1", generation: 1)[:id]).to eq(shown[:id])
    said = JSON.parse(MonadicSharedTools::WorkbenchTools.show_item(said["item"], caller.call(a)))
    expect(said["status"]).to eq("put_away")
    said = JSON.parse(MonadicSharedTools::WorkbenchTools.show_file("b.txt", caller.call(b)))
    expect(said["status"]).to eq("shown_in_work_screen")

    seen = Monadic::Workbench::Observation.for_request(chat_id: chat, tab: "tab-1", generation: 1, request_id: request)
    late = seen.data["work_screen"]["changes"]["recent"].find { |change| change["name"] == "late.txt" }
    expect(late).to include("change" => "placed", "to" => "stash")
  end

  it "brings a put-away file to the desk for a voice turn" do
    user_places("mine.txt")
    reply("made.txt")
    expect(places).to eq("mine.txt" => "stash", "made.txt" => "latest")
    id, = voice
    mine = board.snapshot[:items].find { |item| item[:name] == "mine.txt" }
    origin = { actor: "agent", source: "tool", request_id: id, tab: "tab-1", generation: 1 }
    board.bring(item_id: mine[:id], origin: origin, epoch: Monadic::Workspace::Chats.epoch(chat))
    expect(places).to eq("mine.txt" => "latest", "made.txt" => "stash")
    # The same through its file.
    place("made.txt", of: id)
    expect(places).to eq("mine.txt" => "latest", "made.txt" => "latest")
  end

  it "names no one as Latest's once nothing is there" do
    user_places("mine.txt")
    reply("made.txt")
    board.drop_files(["made.txt"])
    expect(places).to eq("mine.txt" => "stash")
    expect(owner).to eq({})
    user_places("next.txt")
    seen = Monadic::Workbench::Observation.for_request(chat_id: chat, tab: "tab-1", generation: 1, request_id: request)
    expect(seen.data["work_screen"]).not_to have_key("places")
  end

  it "keeps the place of a turn whose end is told again" do
    a = reply("a.txt")
    reply("b.txt")
    Monadic::Workbench::Board.turn_ended(chat, a)
    place("late.txt", of: a)
    expect(places).to include("b.txt" => "latest", "late.txt" => "stash")
  end

  it "takes a Latest placed in a turn as of that turn's end" do
    one, first = voice
    place("a.txt", of: one)
    two, second = voice
    second.end!
    first.end!
    place("late.txt", of: two)
    expect(places).to eq("a.txt" => "latest", "late.txt" => "stash")
  end

  it "takes only the turns of its own chat" do
    Monadic::Workbench::Board.turn_ended(Monadic::Workspace::Ids.generate(:chat), request)
    user_places("mine.txt")
    expect(store.load(chat).fetch("ended_turns", {})).to eq({})
  end

  it "writes nothing for a chat deleted as its turn ended" do
    place("a.md", of: request)
    held = board
    Monadic::Workbench::Retention.discard(chat, store: store)
    held.turn_ended(request)
    expect(File.exist?(store.chat_dir(chat))).to be(false)
  end
end
