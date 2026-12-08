# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require "json"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/channel"
require_relative "../../../lib/monadic/workbench/turn_records"
require_relative "../../../lib/monadic/workbench/whiteboard"
require_relative "../../../lib/monadic/utils/websocket"

# A turn that ends without moving the desk's layers (a spoken turn of a Live
# Conversation that worked on the work screen): the desk is kept for the
# turn's card as any turn's is, and the cards of the conversation name it.
RSpec.describe "A turn kept with the layers where they are" do
  around do |example|
    Dir.mktmpdir("workbench-turn-note-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      @data = File.realpath(@data)
      example.run
    end
  end

  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:origin) { { actor: :user, source: :panel, tab: "tab-1", generation: 1 } }
  let(:epoch) { Monadic::Workspace::Chats.epoch(chat) }
  let(:request) { Monadic::Workspace::Ids.generate(:request) }
  let(:records) { Monadic::Workbench::TurnRecords }
  let(:boards) { Monadic::Workbench::Board }
  let(:whiteboard) { Monadic::Workbench::Whiteboard }
  let(:shapes) { [{ "id" => "a1", "type" => "pen", "color" => "blue", "stroke" => 6, "points" => [[10, 20], [30, 40]] }] }

  before do
    boards.reset!
    boards.live = ->(t) { t == "tab-1" ? 1 : nil }
    Monadic::Workbench::ViewTokens.reset!
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::Workbench::Channel).to receive(:changed)
  end

  after { Monadic::Workspace::Ledger.clear_unsettled! }

  def board = boards.for(chat, store: store)

  def open_file(path)
    full = File.join(@data, path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, "one")
    board.add_file(path: path, origin: origin, epoch: epoch).first
  end

  def drawn_board
    item = whiteboard.create(chat, app_name: "ChatOpenAI", origin: origin, epoch: epoch)
    whiteboard.save(chat, item_id: item["id"], version: item.dig("file", "sha256"), data: { "shapes" => shapes },
                          app_name: "ChatOpenAI", origin: origin, epoch: epoch)
    board.item(item["id"])
  end

  describe "on the board" do
    it "keeps the desk for the turn and moves nothing" do
      item = open_file("notes.txt")
      boards.note_turn(chat, request, "agent")
      record = records.read(chat, request, "agent")
      expect(record["items"].map { |i| [i["id"], i["place"]] }).to eq([[item["id"], "current"]])
      expect(board.item(item["id"])["place"]).to eq("current")
    end

    it "leaves the state of a whiteboard changed in the turn, named by the turn and by its record" do
      open = drawn_board
      boards.note_turn(chat, request, "user", attention: "whiteboard")
      record = records.read(chat, request, "user")
      state = board.item(record["items"].find { |i| i["id"] == open["id"] }["picture"])
      expect(state).to include("turn_copy" => open.dig("file", "sha256"), "place" => "stash",
                               "turn" => { "request_id" => request, "by" => "user" })
      expect(record["attention"]).to eq("whiteboard")
      expect(board.item(open["id"])["place"]).to eq("current")
    end

    it "leaves one state of a whiteboard for the turns that did not change it" do
      drawn_board
      boards.note_turn(chat, request, "user")
      boards.note_turn(chat, request, "agent")
      expect(board.snapshot[:items].count { |i| i[:turn_copy] }).to eq(1)
    end

    it "keeps nothing for a chat that hides words now" do
      open_file("notes.txt")
      allow(Monadic::Utils::Privacy::Taint).to receive(:allows?).with(chat, :work_screen).and_return(false)
      expect(boards.note_turn(chat, request, "agent")).to be_nil
      expect(records.read(chat, request, "agent")).to be_nil
    end

    it "keeps nothing for a chat with no work screen" do
      expect(boards.note_turn(chat, request, "agent")).to be_nil
      expect(records.read(chat, request, "agent")).to be_nil
      expect(store.exists?(chat)).to be(false)
    end
  end

  describe "in a Live Conversation" do
    let(:session) { { Monadic::Workspace::Chats::SESSION_KEY => chat, _ws_generation: 1, parameters: { "app_name" => "LiveConversationOpenAI" }, messages: [] } }
    let(:host) do
      sess = session
      Class.new do
        include WebSocketHelper

        define_method(:session) { sess }
        def send_or_broadcast(_payload, _id); end
        def get_session_params = session[:parameters]
        def detect_language(_text) = "en"
        def sync_session_state!; end
      end.new
    end

    after { WebSocketHelper::Replies.reset! }

    def card(turn, text = "Done.")
      host.send(:sts_send_assistant_card, {}, turn, text, "tab-1", interrupted: false)
      session[:messages].last
    end

    it "gives the card of a turn that worked on the work screen the turn's desk" do
      item = open_file("notes.txt")
      turn = { id: "t1" }
      request_id = host.send(:sts_turn_request!, turn, "tab-1")
      message = card(turn)
      expect(message["reply_to"]).to eq(request_id)
      view = Monadic::Workbench::Channel.turn_view(session, mid: message["mid"], tab: "tab-1", generation: 1, live: boards.live)
      expect(view).to include("status" => "ok", "by" => "agent")
      expect(view["items"].map { |i| i["id"] }).to eq([item["id"]])
    end

    it "gives the card of a turn that did not none" do
      open_file("notes.txt")
      message = card({ id: "t1" })
      expect(message).not_to have_key("reply_to")
      expect(Dir.glob(File.join(@state, "workbench", "**", "turns", "*"))).to be_empty
    end

    it "gives what the user said the desk as they left it, also when it comes after" do
      open = drawn_board
      said = { "mid" => "u1", "role" => "user", "text" => "Colour it." }
      early = { id: "t1", user_msg_ref: said }
      first = host.send(:sts_turn_request!, early, "tab-1", "whiteboard")
      expect(said["request_id"]).to eq(first)
      expect(records.read(chat, first, "user")).to include("attention" => "whiteboard")
      expect(card(early)["reply_to"]).to eq(first)
      expect(board.whiteboard_state_of(open.dig("file", "sha256"))).not_to be_nil

      late = { id: "t2", user_partial: "And" }
      second = host.send(:sts_turn_request!, late, "tab-1")
      expect(late[:desk_request]).to eq(second)
      expect(records.read(chat, second, "user")).not_to be_nil
    end

    it "keeps no desk of the user for a turn nobody spoke in" do
      open_file("notes.txt")
      turn = { id: "t1" }
      request_id = host.send(:sts_turn_request!, turn, "tab-1")
      expect(records.read(chat, request_id, "user")).to be_nil
    end

    it "keeps the desk of a card added to under the card's first request" do
      open_file("notes.txt")
      turn = { id: "t1" }
      first = host.send(:sts_turn_request!, turn, "tab-1")
      message = card(turn, "One moment.")
      later = open_file("more.txt")
      second = host.send(:sts_turn_request!, turn, "tab-1")
      host.send(:sts_fold_tool_continuation, {}, turn, { "transcript" => "Done." }, "tab-1")
      expect(message["reply_to"]).to eq(first)
      expect(records.read(chat, first, "agent")["items"].map { |i| i["id"] }).to include(later["id"])
      expect(records.read(chat, second, "agent")).to be_nil
    end

    it "gives a card folded into another the later desk, and drops the earlier" do
      open_file("notes.txt")
      one = { id: "t1" }
      first = host.send(:sts_turn_request!, one, "tab-1")
      card(one, "First.")
      two = { id: "t2" }
      second = host.send(:sts_turn_request!, two, "tab-1")
      card(two, "Second.")
      expect(host.send(:sts_merge_conversation_fragments!, session, { canon_start: 0 })).to be(true)
      expect(session[:messages].map { |m| m["reply_to"] }).to eq([second])
      expect(records.read(chat, first, "agent")).to be_nil
      expect(records.read(chat, second, "agent")).not_to be_nil
    end

    it "keeps the record another card names, and the one of a card with an item of its own" do
      open_file("notes.txt")
      shared = Monadic::Workspace::Ids.generate(:request)
      job, later = Array.new(2) { Monadic::Workspace::Ids.generate(:request) }
      [shared, job, later].each { |id| boards.note_turn(chat, id, "agent") }
      session[:messages] = [{ "role" => "assistant", "text" => "One.", "reply_to" => shared },
                            { "role" => "assistant", "text" => "Two.", "reply_to" => later },
                            { "role" => "user", "text" => "Go on." },
                            { "role" => "assistant", "text" => "Made.", "reply_to" => job, "artifacts" => [{}] },
                            { "role" => "assistant", "text" => "Three.", "reply_to" => shared }]
      host.send(:sts_merge_conversation_fragments!, session, { canon_start: 0 })
      expect(session[:messages].map { |m| m["reply_to"] }).to eq([later, nil, job])
      expect([shared, job, later].map { |id| records.read(chat, id, "agent").nil? }).to eq([true, false, false])
    end

    it "keeps the record of a card folded away that a card left as it is still names" do
      open_file("notes.txt")
      shared, later = Array.new(2) { Monadic::Workspace::Ids.generate(:request) }
      [shared, later].each { |id| boards.note_turn(chat, id, "agent") }
      session[:messages] = [{ "role" => "assistant", "text" => "One.", "reply_to" => shared },
                            { "role" => "assistant", "text" => "Two.", "reply_to" => later },
                            { "role" => "user", "text" => "Go on." },
                            { "role" => "assistant", "text" => "Three.", "reply_to" => shared }]
      host.send(:sts_merge_conversation_fragments!, session, { canon_start: 0 })
      expect(session[:messages].map { |m| m["reply_to"] }).to eq([later, nil, shared])
      expect(records.read(chat, shared, "agent")).not_to be_nil
    end

    it "takes an id that is not a request's for no record, to show or to drop" do
      open_file("notes.txt")
      outside = File.join(@state, "kept.agent.json")
      File.write(outside, "{}")
      odd = "../../../kept"
      session[:messages] = [{ "mid" => "m1", "role" => "assistant", "text" => "One.", "reply_to" => odd },
                            { "mid" => "m2", "role" => "assistant", "text" => "Two.", "reply_to" => request }]
      view = Monadic::Workbench::Channel.turn_view(session, mid: "m1", tab: "tab-1", generation: 1, live: boards.live)
      expect(view["status"]).to eq("none")
      host.send(:sts_merge_conversation_fragments!, session, { canon_start: 0 })
      expect(File.file?(outside)).to be(true)
    end
  end
end
