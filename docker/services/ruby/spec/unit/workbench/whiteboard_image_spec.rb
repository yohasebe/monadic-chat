# frozen_string_literal: true

require "spec_helper"
require "base64"
require "zlib"
require "tmpdir"
require_relative "../../support/board_on_image"
require_relative "../../../lib/monadic/workbench/whiteboard"
require_relative "../../../lib/monadic/workbench/image_tool"
require_relative "../../../lib/monadic/workbench/caller"
require_relative "../../../lib/monadic/utils/boolean_parser"
require_relative "../../../lib/monadic/workbench/look"
require_relative "../../../lib/monadic/workbench/picture"

# The open whiteboard drawn on in a turn leaves a copy of itself as the turn
# left it; a page paints the copy, the first image taken is kept beside the
# board, and the copy's item becomes it. The open board stays in Now.
RSpec.describe "a whiteboard made an image" do
  include BoardOnImage

  around do |example|
    Dir.mktmpdir("workbench-whiteboard-image-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      @data = File.realpath(@data)
      example.run
    end
  end

  let(:whiteboard) { Monadic::Workbench::Whiteboard }
  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:origin) { { actor: :user, source: :panel, tab: "tab-1", generation: 1 } }
  let(:epoch) { Monadic::Workspace::Chats.epoch(chat) }
  let(:board) { Monadic::Workbench::Board.for(chat) }

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(t) { t == "tab-1" ? 1 : nil }
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::Workbench::Channel).to receive(:changed)
  end

  after do
    Monadic::Workspace::Ledger.clear_unsettled!
  end

  # A whole PNG of width × height (one color, salt in its pixels).
  def png(width = 1600, height = 1000, salt: 0)
    chunk = ->(type, body) { [body.bytesize].pack("N") + type.b + body + [Zlib.crc32(type.b + body)].pack("N") }
    rows = ("\x00".b + ([salt % 256] * 3 * width).pack("C*")) * height
    "\x89PNG\r\n\x1A\n".b + chunk.call("IHDR", [width, height, 8, 2, 0, 0, 0].pack("NNCCCCC")) +
      chunk.call("IDAT", Zlib::Deflate.deflate(rows)) + chunk.call("IEND", "".b)
  end

  def next_turn!
    request = Monadic::Workspace::Ids.generate(:request)
    board.begin_reply(request)
    board.end_reply(request)
  end

  def take(item, image, version: item.dig("file", "sha256"))
    whiteboard.take_image(chat, item_id: item["id"], version: version, image: Base64.strict_encode64(image),
                                app_name: "ChatOpenAI", epoch: epoch)
  end

  # The copy the turn left of a board drawn on in it.
  def left_now(background: nil)
    item = if background
             board_on_image(chat, background, origin: origin, epoch: epoch)
           else
             whiteboard.create(chat, app_name: "ChatOpenAI", origin: origin, epoch: epoch)
           end
    whiteboard.save(chat, item_id: item["id"], version: item.dig("file", "sha256"), app_name: "ChatOpenAI",
                          origin: origin, epoch: epoch, data: { "version" => background ? 2 : 1,
                                                                "shapes" => [{ "id" => "a", "type" => "rect", "x" => 1,
                                                                               "y" => 1, "w" => 9, "h" => 9 }] })
    next_turn!
    copy = board.snapshot[:items].find { |i| i[:frozen] } or raise "no copy"
    board.item(copy[:id])
  end

  def refused(reason)
    raise_error(whiteboard::Refused) { |e| expect(e.message).to eq(reason) }
  end

  it "waits for its image once it left Now, and takes the first a page paints at that version" do
    item = left_now
    version = item.dig("file", "sha256")
    expect(board.image_pending(item["id"])).to eq(version)
    expect(board.snapshot[:items].find { |i| i[:id] == item["id"] }).to include(frozen: true, image_pending: version, place: "stash")

    first = png(salt: 1)
    made = take(item, first)
    expect(made).to include("id" => item["id"], "place" => item["place"], "by" => "user")
    expect(made["file"]).to include("preview" => "image")
    expect(made.dig("file", "path")).to end_with("/whiteboards/whiteboard-1-t1.png")
    expect(made["board_source"]).to eq("path" => item.dig("file", "path"), "sha256" => version)
    expect(File.binread(File.join(@data, made.dig("file", "path")))).to eq(first)
    # Another tab's image of the same version comes too late: the first stays.
    expect { take(item, png(salt: 2)) }.to refused("done")
    expect(File.binread(File.join(@data, made.dig("file", "path")))).to eq(first)
    expect(board.image_pending(item["id"])).to be_nil
    # Now an image: no longer a board in the view; the open board stays.
    expect(board.snapshot[:items].find { |i| i[:id] == item["id"] }).to include(frozen: nil, image_pending: nil)
    expect(board.snapshot[:items].count { |i| i[:place] == "current" }).to eq(1)
  end

  it "takes no image of a board in Now, of another version, or of bytes that are not one" do
    item = left_now
    open = board.item(board.snapshot[:items].find { |i| i[:place] == "current" }[:id])
    expect { take(open, png) }.to refused("stale")
    expect { take(item, png, version: "0" * 64) }.to refused("stale")
    expect { take(item, png(800, 500)) }.to refused("bad_image")
    expect { take(item, png[0...-12]) }.to refused("bad_image")
    expect { take(item, "GIF89a not a png".b) }.to refused("bad_image")
    expect do
      whiteboard.take_image(chat, item_id: item["id"], version: item.dig("file", "sha256"), image: "not base64!",
                                  app_name: "ChatOpenAI", epoch: epoch)
    end.to refused("bad_image")
    expect(Dir.glob(File.join(@data, "**", "*.png"))).to be_empty
  end

  it "keeps the image under the next free name when the board's is taken, leaving that file as it is" do
    item = left_now
    taken = File.join(@data, File.dirname(item.dig("file", "path")), "whiteboard-1-t1.png")
    File.binwrite(taken, "the user's own")
    made = take(item, png)
    expect(made.dig("file", "path")).to end_with("/whiteboards/whiteboard-1-t1-2.png")
    expect(File.binread(taken)).to eq("the user's own")
  end

  it "does not give a board's number again, also once the board and its copies are gone" do
    item = left_now
    made = take(item, png)
    open = board.snapshot[:items].find { |i| i[:place] == "current" }
    board.accept(item_id: open[:id], action: "stash", operation_id: "op-clear-0001", epoch: epoch, sha256: open[:version])
    Dir.glob(File.join(@data, "**", "whiteboard-1*")).each { |f| File.delete(f) }
    expect(whiteboard.create(chat, app_name: "ChatOpenAI", origin: origin, epoch: epoch).dig("file", "path"))
      .to end_with("whiteboard-2.wb.json")
    expect(made.dig("file", "path")).to end_with("whiteboard-1-t1.png")
  end

  it "does not paint or delete a copy whose file was replaced and opened again" do
    item = left_now
    file = File.join(@data, item.dig("file", "path"))
    File.write(file, JSON.generate(whiteboard.clean({ "shapes" => [] })))
    opened, = board.add_file(path: item.dig("file", "path"), origin: origin, epoch: epoch, wait: 0)
    expect(board.image_pending(opened["id"])).to be_nil
    expect { take(opened, png) }.to refused("stale")
    expect(File).to exist(file)
  end

  it "gives each turn's copy and its image a name of its own, turn after turn, and keeps each copy as a state" do
    item = whiteboard.create(chat, app_name: "ChatOpenAI", origin: origin, epoch: epoch)
    paths = Array.new(25) do |k|
      current = board.item(item["id"])
      whiteboard.save(chat, item_id: item["id"], version: current.dig("file", "sha256"), app_name: "ChatOpenAI",
                            origin: origin, epoch: epoch,
                            data: { "shapes" => [{ "id" => "a", "type" => "rect", "x" => k + 1, "y" => 1, "w" => 9, "h" => 9 }] })
      next_turn!
      copy = board.snapshot[:items].find { |i| i[:image_pending] }
      take(board.item(copy[:id]), png).dig("file", "path")
    end
    expect(paths.uniq.size).to eq(25)
    expect(paths.last).to end_with("whiteboard-1-t25.png")
    expect(Dir.glob(File.join(@data, "**", "*-t*.wb.json")).size).to eq(25)
  end

  it "makes the copy of a board drawn on a picture an image of its sheet, and keeps the copy as the state" do
    item = left_now(background: { "sha256" => "a" * 64, "content_type" => "image/png", "pixel_width" => 300,
                                  "pixel_height" => 400, "orientation" => 1 })
    copy = File.join(@data, item.dig("file", "path"))
    expect(JSON.parse(File.read(copy))).to include("version" => 2, "width" => 1200, "height" => 1600)
    expect(board.image_pending(item["id"])).to eq(item.dig("file", "sha256"))
    expect { take(item, png) }.to refused("bad_image")

    made = take(item, png(1200, 1600))
    expect(made.dig("file", "path")).to end_with("/whiteboards/whiteboard-1-t1.png")
    expect(File).to exist(copy)
    expect(made.dig("state", "path")).to eq(item.dig("file", "path"))
  end

  it "keeps the image's text as sent through what every message of a page goes through" do
    text = Base64.strict_encode64(png)
    parsed = BooleanParser.parse_hash({ "message" => "WORKBENCH_WHITEBOARD_IMAGE", "item_id" => "i_1", "png" => text })
    expect(parsed["png"]).to eq(text)
  end

  describe "a board with text written on it, made an image" do
    let(:session) { { chat_id: chat, parameters: {}, messages: [] } }

    # A board with text written on it, out of Now and made an image.
    def image_of(text)
      item = whiteboard.create(chat, app_name: "ChatOpenAI", origin: origin, epoch: epoch)
      whiteboard.save(chat, item_id: item["id"], version: item.dig("file", "sha256"), app_name: "ChatOpenAI",
                            origin: origin, epoch: epoch,
                            data: { "shapes" => [{ "id" => "t", "type" => "text", "x" => 5, "y" => 5, "text" => text }] })
      next_turn!
      copy = board.snapshot[:items].find { |i| i[:frozen] }
      take(board.item(copy[:id]), png)
    end

    # What Look reads of item, named by the AI (as Look.run reads it).
    def looked(item, caller)
      Monadic::Workbench::Look.read(board, Monadic::Workbench::Board::Target.new(board.item(item["id"]), nil), "whole",
                                    caller: caller, deadline: Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5, named: true)
    end

    it "is looked at as an image" do
      item = image_of("Plan A")
      caller = Monadic::Workbench::Caller.new(chat_id: chat, epoch: epoch, request_id: Monadic::Workspace::Ids.generate(:request),
                                              session: session, tab: "tab-1", generation: 1)
      expect(looked(item, caller)).to include(kind: "image")
    end
  end

  it "takes no image that carries anything but the picture, or a chunk not whole" do
    item = left_now
    chunk = ->(type, body) { [body.bytesize].pack("N") + type.b + body + [Zlib.crc32(type.b + body)].pack("N") }
    whole = png
    with_text = whole.byteslice(0, 33) + chunk.call("tEXt", "Comment\0Zebulon Quartzfield".b) + whole.byteslice(33..)
    with_exif = whole.byteslice(0, 33) + chunk.call("eXIf", "MM\0*".b) + whole.byteslice(33..)
    broken = whole.dup
    broken.setbyte(40, (broken.getbyte(40) + 1) % 256)
    [with_text, with_exif, broken].each { |bytes| expect { take(item, bytes) }.to refused("bad_image") }
    expect(take(item, whole)["file"]).to include("preview" => "image")
  end

  it "edits nothing from a board waiting for its image" do
    item = left_now
    # In the whiteboard's drawer: brought onto the desk to be used.
    board.bring(item_id: item["id"], origin: origin.merge(actor: :agent, request_id: nil), epoch: epoch)
    caller = Monadic::Workbench::Caller.new(chat_id: chat, epoch: epoch, request_id: Monadic::Workspace::Ids.generate(:request),
                                            session: {}, tab: "tab-1", generation: 1)
    expect do
      Monadic::Workbench::ImageTool.edit_source(session: { chat_id: chat, messages: [] }, workbench: caller, images: nil,
                                                item: item["id"])
    end.to raise_error(Monadic::Workbench::ImageTool::NoSource, /being made an image/)
  end

  describe "a turn's copy on the work screen" do
    let(:rect) { { "id" => "a", "type" => "rect", "x" => 1, "y" => 1, "w" => 9, "h" => 9 } }

    def turn_view(mid, messages)
      Monadic::Workbench::Channel.turn_view({ chat_id: chat, _ws_generation: 1, messages: messages }, mid: mid, tab: "tab-1",
                                                                                                    generation: 1, live: ->(_t) { 1 })
    end

    def copies = board.snapshot[:items].select { |i| i[:turn_copy] }

    it "is not shown on the desk, is still made an image, and shows the board on the card of the turn that left it only" do
      item = whiteboard.create(chat, app_name: "ChatOpenAI", origin: origin, epoch: epoch)
      whiteboard.save(chat, item_id: item["id"], version: item.dig("file", "sha256"), app_name: "ChatOpenAI",
                            origin: origin, epoch: epoch, data: { "shapes" => [rect] })
      request = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(request)
      board.end_reply(request)
      expect(copies.size).to eq(1)
      expect(board.snapshot[:items].find { |i| i[:id] == item["id"] }[:turn_copy]).to be_nil
      made = take(board.item(copies.first[:id]), png)
      expect(copies.map { |i| i[:id] }).to eq([made["id"]])

      messages = [{ "mid" => "m_u", "role" => "user", "request_id" => request },
                  { "mid" => "m_a", "role" => "assistant", "reply_to" => request }]
      # The user's turn drew on it: its card shows the board as it left it.
      view = turn_view("m_u", messages)
      expect(view["items"]).to contain_exactly(include("id" => item["id"], "now" => "same", "preview" => "image"))
      expect(view["assets"].keys).to eq([item["id"]])
      # The open board is as the turn left it: there is nothing to restore.
      expect(view["items"].first).not_to have_key("way_back")
      # The reply left it untouched: its card shows the board by the state
      # kept of the same version.
      view = turn_view("m_a", messages)
      expect(view["items"]).to contain_exactly(include("id" => item["id"], "now" => "same", "preview" => "image"))
      expect(view["assets"].keys).to eq([item["id"]])
    end

    it "draws the board from its file when no picture of the turn's version is an image yet" do
      item = whiteboard.create(chat, app_name: "ChatOpenAI", origin: origin, epoch: epoch)
      whiteboard.save(chat, item_id: item["id"], version: item.dig("file", "sha256"), app_name: "ChatOpenAI",
                            origin: origin, epoch: epoch, data: { "shapes" => [rect] })
      request = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(request)
      board.end_reply(request)
      view = turn_view("m_a", [{ "mid" => "m_a", "role" => "assistant", "reply_to" => request }])
      expect(view["items"]).to contain_exactly(include("id" => item["id"], "now" => "same", "render" => "whiteboard"))
      expect(view["renders"].keys).to eq([item["id"]])
    end

    it "shows the picture of the turn's version once the board has changed since" do
      item = whiteboard.create(chat, app_name: "ChatOpenAI", origin: origin, epoch: epoch)
      whiteboard.save(chat, item_id: item["id"], version: item.dig("file", "sha256"), app_name: "ChatOpenAI",
                            origin: origin, epoch: epoch, data: { "shapes" => [rect] })
      first = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(first)
      board.end_reply(first)
      take(board.item(copies.first[:id]), png)
      second = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(second)
      board.end_reply(second)
      now = board.item(item["id"])
      whiteboard.save(chat, item_id: item["id"], version: now.dig("file", "sha256"), app_name: "ChatOpenAI",
                            origin: origin, epoch: epoch, data: { "shapes" => [rect.merge("w" => 20)] })
      view = turn_view("m_a", [{ "mid" => "m_a", "role" => "assistant", "reply_to" => second }])
      # The open board can be made that state again.
      state = copies.first[:id]
      expect(view["items"].first["way_back"]).to eq("action" => "restore", "item_id" => state, "version" => now.dig("file", "sha256"))
      expect(board.whiteboard_state(state, version: now.dig("file", "sha256"))["sha256"]).to eq(now.dig("file", "sha256"))
      expect(view["items"]).to contain_exactly(include("id" => item["id"], "now" => "same", "preview" => "image"))
      expect(view["assets"].keys).to eq([item["id"]])
    end

    it "shows the board on the card of a turn that looked at it without drawing, by the copy it left" do
      item = whiteboard.create(chat, app_name: "ChatOpenAI", origin: origin, epoch: epoch)
      whiteboard.save(chat, item_id: item["id"], version: item.dig("file", "sha256"), app_name: "ChatOpenAI",
                            origin: origin, epoch: epoch, data: { "shapes" => [rect] })
      first = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(first)
      board.end_reply(first)
      take(board.item(copies.first[:id]), png)
      second = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(second)
      board.looked_at!(item["id"])
      board.end_reply(second)
      expect(copies.size).to eq(1)
      view = turn_view("m_a", [{ "mid" => "m_a", "role" => "assistant", "reply_to" => second }])
      expect(view["items"]).to contain_exactly(include("id" => item["id"], "now" => "same", "preview" => "image"))
    end

    it "lists the board without an image on the card of a turn that only looked at a blank board, and keeps no state of it" do
      item = whiteboard.create(chat, app_name: "ChatOpenAI", origin: origin, epoch: epoch)
      request = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(request)
      board.looked_at!(item["id"])
      board.end_reply(request)
      expect(copies).to be_empty
      view = turn_view("m_a", [{ "mid" => "m_a", "role" => "assistant", "reply_to" => request }])
      expect(view["items"].map { |i| i["id"] }).to eq([item["id"]])
      expect(view["items"].first).not_to include("preview" => "image")
      # Drawn from its file, still at that version.
      expect(view["renders"].keys).to eq([item["id"]])
    end

    it "is shown on the desk once it is opened itself, or brought before the user by its id" do
      made = take(left_now, png)
      board.add_file(path: made.dig("file", "path"), origin: origin, epoch: epoch, wait: 0)
      expect(board.snapshot[:items].find { |i| i[:id] == made["id"] }).to include(turn_copy: nil, place: "current")

      item = board.item(board.open_whiteboard_item[:id])
      whiteboard.save(chat, item_id: item["id"], version: item.dig("file", "sha256"), app_name: "ChatOpenAI",
                            origin: origin, epoch: epoch, data: { "shapes" => [rect.merge("w" => 20)] })
      next_turn!
      second = copies.first
      board.bring(item_id: second[:id], origin: origin, epoch: epoch)
      expect(board.snapshot[:items].find { |i| i[:id] == second[:id] }).to include(turn_copy: nil, place: "current")
    end
  end
end
