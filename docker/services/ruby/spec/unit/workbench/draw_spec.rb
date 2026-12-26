# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require "json"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/draw"
require_relative "../../../lib/monadic/shared_tools/workbench_tools"
require_relative "../../../lib/monadic/utils/websocket"
require_relative "../../../lib/monadic/history/serializer"

# The AI draws on a whiteboard of the work screen: on the one the tab shows
# or a new one, adding shapes, changing and removing them by id, and the
# reply keeps what it added so deleting its message takes it off again.
RSpec.describe Monadic::Workbench::Draw do
  around do |example|
    Dir.mktmpdir("workbench-draw-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      @data = File.realpath(@data)
      example.run
    end
  end

  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:request_id) { Monadic::Workspace::Ids.generate(:request) }
  let(:epoch) { Monadic::Workspace::Chats.epoch(chat) }
  let(:user) { { actor: :user, source: :panel, tab: "tab-1", generation: 1 } }
  let(:session) { { parameters: { "app_name" => "ChatOpenAI" } } }
  let(:whiteboard) { Monadic::Workbench::Whiteboard }

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(t) { t == "tab-1" ? 1 : nil }
    described_class.reset!
    Monadic::Workbench::Made.reset!
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::Workbench::Channel).to receive(:changed)
    allow(Monadic::Workbench::Shown).to receive(:running?).and_return(true)
    allow(Monadic::Workbench::Shown).to receive(:add)
  end

  after { Monadic::Workspace::Ledger.clear_unsettled! }

  # The reply is open: what the AI places goes into Now (the user's turn
  # ended when the message was accepted).
  before { Monadic::Workbench::Board.for(chat).begin_reply(request_id) }

  def caller_for
    Monadic::Workbench::Caller.new(chat_id: chat, epoch: epoch, request_id: request_id, session: session, tab: "tab-1",
                                   generation: 1)
  end

  def shapes_of(item) = JSON.parse(File.read(File.join(@data, item.dig("file", "path"))))["shapes"]

  def kept(path) = JSON.parse(File.read(File.join(@data, path)))["shapes"]

  let(:diagram) do
    JSON.generate([{ "id" => "order", "type" => "box", "x" => 100, "y" => 100, "w" => 220, "h" => 120, "text" => "Order" },
                   { "id" => "link", "type" => "arrow", "from" => "order", "to" => "ship" },
                   { "id" => "ship", "type" => "ellipse", "x" => "600", "y" => 100, "w" => 220, "h" => 120,
                     "text" => "Ship", "color" => "green" }])
  end

  it "draws on a new whiteboard when the tab shows none, the reply making it, and joins shapes by id" do
    done = described_class.run(caller_for, shapes: diagram)
    path = done[:item].dig("file", "path")
    expect(path).to end_with("/whiteboards/whiteboard-1.wb.json")
    expect(Monadic::Workbench::Made.pending(request_id)).to eq([path])
    expect(done[:added]).to eq(%w[order ship link])
    order, ship, link = shapes_of(done[:item])
    expect(order).to include("type" => "rect", "by" => "ai", "color" => "navy", "stroke" => 3, "fill" => "light", "text" => "Order", "size" => 40)
    expect(ship).to include("type" => "ellipse", "x" => 600.0, "color" => "green", "fill" => "light")
    # Its ends at the middles of the two shapes (drawn at their edges).
    expect(link).to include("from" => "order", "to" => "ship", "x1" => 210.0, "y1" => 160.0, "x2" => 710.0, "y2" => 160.0)
    expect(described_class.seal(request_id)).to eq([{ "path" => path, "ids" => %w[order ship link] }])
  end

  it "draws again on the whiteboard of this reply in Now: changes and removes by id" do
    board = described_class.run(caller_for, shapes: [{ "id" => "u1", "type" => "rect", "x" => 0, "y" => 0, "w" => 50, "h" => 50 },
                                                     { "id" => "u2", "type" => "line", "x1" => 0, "y1" => 0, "x2" => 9, "y2" => 9 }])[:item]
    done = described_class.run(caller_for, shapes: [{ "id" => "u1", "x" => 300 }, { "type" => "text", "x" => 5, "y" => 5,
                                                                                    "text" => "Note" }],
                                           remove: ["u2"])
    expect(done[:item]["id"]).to eq(board["id"])
    expect(done[:changed]).to eq(["u1"])
    expect(done[:removed]).to eq(["u2"])
    expect(done[:added].size).to eq(1)
    expect(done[:added].first).to start_with("ai-")
    shapes = shapes_of(done[:item])
    expect(shapes.map { |s| s["id"] }).to eq(["u1", done[:added].first])
    expect(shapes[0]).to include("x" => 300.0, "w" => 50.0)
  end

  it "draws on the whiteboard open in Now across turns, and makes no second one while it is open" do
    turn = Monadic::Workbench::Board.for(chat)
    turn.end_reply(request_id)
    mine = whiteboard.create(chat, app_name: "ChatOpenAI", origin: user, epoch: epoch)
    # The user's message ends the user's turn: the open board stays in Now.
    turn.begin_reply(request_id)
    expect(turn.item(mine["id"])).to include("place" => "current")
    expect(turn.item(mine["id"])).not_to have_key("frozen")
    drawn = described_class.run(caller_for, shapes: diagram)[:item]
    expect(drawn["id"]).to eq(mine["id"])
    expect { described_class.run(caller_for, shapes: diagram, new_board: true) }
      .to raise_error(described_class::Refused, /open in Now \(#{mine["id"]}\)/)
    # The user does not draw on it while the reply runs.
    expect do
      whiteboard.save(chat, item_id: mine["id"], version: turn.item(mine["id"]).dig("file", "sha256"), app_name: "ChatOpenAI",
                            origin: user, epoch: epoch, data: { "shapes" => [] })
    end.to raise_error(whiteboard::Refused, /reply/)
  end

  describe "where the shapes go" do
    let(:layout) { Monadic::Workbench::WhiteboardLayout }

    it "lays out new boxes by their arrows when asked, apart and joined at their middles" do
      flow = [{ "id" => "a", "type" => "box", "text" => "Order" }, { "id" => "b", "type" => "box", "text" => "Pay" },
              { "id" => "c", "type" => "box", "text" => "Ship" },
              { "type" => "arrow", "from" => "a", "to" => "b" }, { "type" => "arrow", "from" => "b", "to" => "c" }]
      done = described_class.run(caller_for, shapes: flow, layout: "right")
      shapes = shapes_of(done[:item]).to_h { |sh| [sh["id"], sh] }
      expect(shapes["a"]["x"]).to be < shapes["b"]["x"]
      expect(shapes["b"]["x"]).to be < shapes["c"]["x"]
      %w[a b c].combination(2).each do |p, q|
        expect(layout.overlap?(layout.bounds(shapes[p]), layout.bounds(shapes[q]))).to be false
      end
      link = shapes.values.find { |sh| sh["from"] == "a" }
      expect([link["x1"], link["y1"]]).to eq([shapes["a"]["x"] + (shapes["a"]["w"] / 2), shapes["a"]["y"] + (shapes["a"]["h"] / 2)])
      expect(done[:issues]).to eq([])
      expect { described_class.run(caller_for, shapes: flow, layout: "diagonal") }.to raise_error(described_class::Refused, /layout/)
    end

    it "places the texts lines join with the boxes, and tells where each was put" do
      flow = [{ "id" => "g", "type" => "text", "text" => "Grammar", "size" => 40, "x" => 5, "y" => 5 },
              { "id" => "m", "type" => "box", "text" => "Merge" }, { "id" => "title", "type" => "text", "text" => "Map", "x" => 700, "y" => 800 },
              { "type" => "arrow", "from" => "g", "to" => "m" }]
      done = described_class.run(caller_for, shapes: flow, layout: "right")
      shapes = shapes_of(done[:item]).to_h { |sh| [sh["id"], sh] }
      expect(shapes["g"]["x"] + layout.bounds(shapes["g"])[2]).to be < shapes["m"]["x"]
      expect(shapes["title"]).to include("x" => 700.0, "y" => 800.0)
      expect(done[:placed].map { |p| p["id"] }).to contain_exactly("g", "m")
      expect(done[:placed].find { |p| p["id"] == "m" }).to include("x" => shapes["m"]["x"].round, "w" => shapes["m"]["w"].round)
      expect(done[:issues]).to eq([])
    end

    it "lays out nothing the AI did not ask to: shapes given places stay there" do
      done = described_class.run(caller_for, shapes: [
        { "id" => "a", "type" => "box", "x" => 900, "y" => 600, "text" => "A" }, { "id" => "b", "type" => "box", "x" => 100, "y" => 100, "text" => "B" },
        { "type" => "arrow", "from" => "a", "to" => "b" }
      ])
      shapes = shapes_of(done[:item]).to_h { |sh| [sh["id"], sh] }
      expect(shapes["a"]).to include("x" => 900.0, "y" => 600.0)
      expect(shapes["b"]).to include("x" => 100.0, "y" => 100.0)
      expect(done[:placed]).to eq([])
    end

    it "joins the rows of a diagram laid out down from below to above, and tells a line with little room" do
      done = described_class.run(caller_for, layout: "down", shapes: [
        { "id" => "a", "type" => "box", "text" => "A" }, { "id" => "b", "type" => "box", "text" => "B" }, { "id" => "c", "type" => "box", "text" => "C" },
        { "id" => "ab", "type" => "arrow", "from" => "a", "to" => "b" }, { "id" => "ac", "type" => "arrow", "from" => "a", "to" => "c" }
      ])
      list = shapes_of(done[:item])
      a = layout.bounds(list.find { |sh| sh["id"] == "a" })
      %w[ab ac].each { |id| expect(layout.path_of(list.find { |sh| sh["id"] == id }, list).first[1]).to eq(a[1] + a[3]) }
      expect(done[:issues]).to eq([])
      near = described_class.run(caller_for, layout: "exact", shapes: [{ "id" => "b", "x" => a[0], "y" => a[1] + a[3] + 10 }])
      expect(near[:issues]).to eq([])
      near = described_class.run(caller_for, shapes: [{ "id" => "ab", "text" => "x" }])
      expect(near[:issues]).to eq(["ab has little room between a and b"])
    end

    it "gives a diagram that needs the room smaller texts, and leaves a size the AI gave" do
      size_of = lambda do |count, extra = {}|
        ids = (1..count).map { |n| "s#{n}" }
        drawn = described_class.run(caller_for, layout: "right", shapes: ids.map { |id| { "id" => id, "type" => "box", "text" => "Step" }.merge(extra) } +
          ids.each_cons(2).map { |from, to| { "type" => "arrow", "from" => from, "to" => to } })
        list = shapes_of(drawn[:item])
        described_class.run(caller_for, remove: list.map { |sh| sh["id"] })
        list.filter_map { |sh| sh["size"] }.uniq
      end
      expect(size_of.call(4)).to eq([40])
      expect(size_of.call(8)).to eq([32])
      expect(size_of.call(4, "size" => 48)).to eq([48])
    end

    it "fills no box of a picture unasked" do
      done = described_class.run(caller_for, layout: "exact", shapes: [{ "id" => "wall", "type" => "box", "x" => 100, "y" => 100, "w" => 200, "h" => 200 }])
      expect(shapes_of(done[:item])[0]).to include("fill" => "none", "color" => "navy", "stroke" => 3)
    end

    it "takes one of two arrows between the same shapes round them: the one that leads back, else the later" do
      done = described_class.run(caller_for, layout: "right", shapes: [
        { "id" => "a", "type" => "box", "text" => "A" }, { "id" => "b", "type" => "box", "text" => "B" },
        { "id" => "back", "type" => "arrow", "from" => "b", "to" => "a", "text" => "again" }, { "id" => "on", "type" => "arrow", "from" => "a", "to" => "b" }
      ])
      list = shapes_of(done[:item])
      ways = ->(shapes) { %w[on back].map { |id| layout.path_of(shapes.find { |sh| sh["id"] == id }, shapes).size } }
      expect(ways.call(list)).to eq([2, 4]).or eq([4, 2])
      a, b = %w[a b].map { |id| list.find { |sh| sh["id"] == id } }
      expect(ways.call(list)).to eq(a["x"] < b["x"] ? [2, 4] : [4, 2])
      same = list.map { |sh| sh["id"] == "back" ? sh.merge("from" => "a", "to" => "b") : sh }
      expect(ways.call(same)).to eq(same.index { |sh| sh["id"] == "on" } < same.index { |sh| sh["id"] == "back" } ? [2, 4] : [4, 2])
    end

    it "arranges the shapes named on the board, with new ones, and leaves the others" do
      described_class.run(caller_for, shapes: [
        { "id" => "a", "type" => "box", "x" => 900, "y" => 600, "text" => "A" }, { "id" => "b", "type" => "box", "x" => 100, "y" => 100, "text" => "B" },
        { "id" => "other", "type" => "box", "x" => 1300, "y" => 900, "text" => "C" },
        { "id" => "ab", "type" => "arrow", "from" => "a", "to" => "b" }
      ])
      done = described_class.run(caller_for, arrange: %w[a b], layout: "right", shapes: [
        { "id" => "n", "type" => "box", "text" => "N" }, { "type" => "arrow", "from" => "b", "to" => "n" }
      ])
      shapes = shapes_of(done[:item]).to_h { |sh| [sh["id"], sh] }
      expect(%w[a b n].map { |id| shapes[id]["x"] }).to eq(%w[a b n].map { |id| shapes[id]["x"] }.sort)
      expect(shapes["a"]["x"]).to eq(100.0)
      expect(shapes["other"]).to include("x" => 1300.0, "y" => 900.0)
      expect(done[:changed]).to contain_exactly("a", "b")
      expect(done[:placed].map { |p| p["id"] }).to contain_exactly("a", "b", "n")

      described_class.run(caller_for, shapes: [{ "id" => "n", "x" => 700, "y" => 640 }])
      expect(kept(done[:item].dig("file", "path")).find { |sh| sh["id"] == "n" }).to include("x" => 700.0, "y" => 640.0)
      expect { described_class.run(caller_for, arrange: %w[a b]) }.to raise_error(described_class::Refused, /arrange needs layout/)
      expect { described_class.run(caller_for, arrange: %w[ab], layout: "right") }.to raise_error(described_class::Refused, /names no box/)
    end

    it "moves nothing of the board when the shapes arranged do not fit on it" do
      ids = (1..8).map { |n| "s#{n}" }
      done = described_class.run(caller_for, shapes: ids.each_with_index.map { |id, n|
        { "id" => id, "type" => "box", "x" => 40 + ((n % 4) * 300), "y" => 40 + ((n / 4) * 300), "w" => 260, "h" => 80, "text" => id }
      } + ids.each_cons(2).map { |from, to| { "type" => "arrow", "from" => from, "to" => to } })
      before = shapes_of(done[:item])
      expect { described_class.run(caller_for, arrange: ids, layout: "right") }
        .to raise_error(described_class::Refused, /nothing was moved: .*larger than the board/)
      after = described_class.run(caller_for, shapes: [{ "id" => "last", "type" => "box", "x" => 40, "y" => 900, "text" => "L" }])
      expect(shapes_of(after[:item]).reject { |sh| sh["id"] == "last" }).to eq(before)
    end

    it "draws new shapes that go a little over the board, and refuses more, saying why each time" do
      row = lambda do |count|
        ids = (1..count).map { |n| "s#{n}" }
        ids.map { |id| { "id" => id, "type" => "box", "w" => 300, "h" => 80, "text" => id } } +
          ids.each_cons(2).map { |from, to| { "type" => "arrow", "from" => from, "to" => to } }
      end
      expect { described_class.run(caller_for, layout: "right", shapes: row.call(12)) }
        .to raise_error(described_class::Refused, /not drawn: .*larger than the board; use fewer or smaller ones/)
      done = described_class.run(caller_for, layout: "right", shapes: row.call(6))
      expect(done[:placed].size).to eq(6)
      expect(done[:issues].join).to include("larger than the board")
    end

    it "marks the lines of rows, takes the mark off for columns, and keeps no other mark" do
      shapes = [{ "id" => "a", "type" => "box", "x" => 40, "y" => 40, "text" => "A" },
                { "id" => "b", "type" => "box", "x" => 500, "y" => 40, "text" => "B" },
                { "id" => "ab", "type" => "arrow", "from" => "a", "to" => "b", "flow" => "up" }]
      flow = ->(done) { shapes_of(done[:item]).find { |sh| sh["id"] == "ab" }["flow"] }
      expect(flow.call(described_class.run(caller_for, shapes: shapes))).to be_nil
      expect(flow.call(described_class.run(caller_for, arrange: %w[a b], layout: "down"))).to eq("down")
      expect(flow.call(described_class.run(caller_for, arrange: %w[a b], layout: "right"))).to be_nil
    end

    it "moves a new box off what is drawn, grows a box to its text, and tells both" do
      described_class.run(caller_for, shapes: [{ "id" => "mine", "type" => "rect", "x" => 400, "y" => 400, "w" => 200, "h" => 100 }])
      done = described_class.run(caller_for, shapes: [{ "id" => "n", "type" => "box", "x" => 450, "y" => 420, "w" => 60, "h" => 30,
                                                        "text" => "A rather long label" }])
      shapes = shapes_of(done[:item]).to_h { |sh| [sh["id"], sh] }
      expect(layout.overlap?(layout.bounds(shapes["n"]), layout.bounds(shapes["mine"]))).to be false
      expect(shapes["n"]["w"]).to be > 60
      expect(done[:adjusted].map { |a| a.keys.sort }).to contain_exactly(%w[grew id], %w[id moved])
      expect(shapes["mine"]).to include("x" => 400.0, "y" => 400.0)
    end

    it "draws a path from SVG path data and leaves it, and a pen stroke, where they are drawn over other shapes" do
      described_class.run(caller_for, shapes: [{ "id" => "mine", "type" => "rect", "x" => 400, "y" => 400, "w" => 200, "h" => 100 }])
      done = described_class.run(caller_for, shapes: [
        { "id" => "wing", "type" => "path", "d" => "M450 420 h100 v60 h-100 z", "color" => "none", "fill_color" => "orange" },
        { "id" => "ink", "type" => "pen", "points" => [[450, 420], [550, 480]] }
      ])
      shapes = shapes_of(done[:item]).to_h { |sh| [sh["id"], sh] }
      expect(shapes["wing"]).to include("color" => "none", "fill_color" => "orange", "by" => "ai")
      expect(shapes["wing"]["outline"]).to eq([["M", 450.0, 420.0], ["L", 550.0, 420.0], ["L", 550.0, 480.0], ["L", 450.0, 480.0], ["Z"]])
      expect(shapes["wing"]).not_to have_key("d")
      expect(shapes["ink"]["points"]).to eq([[450.0, 420.0], [550.0, 480.0]])
      expect(done[:adjusted]).to eq([])
      expect(done[:issues]).to eq([])

      # Given x and y, the path is moved: its box's top left goes there.
      described_class.run(caller_for, shapes: [{ "id" => "wing", "x" => 100, "y" => 50 }])
      expect(kept(done[:item].dig("file", "path")).find { |sh| sh["id"] == "wing" }["outline"].first(2))
        .to eq([["M", 100.0, 50.0], ["L", 200.0, 50.0]])

      expect { described_class.run(caller_for, shapes: [{ "type" => "path", "d" => "M0 0 Lx" }]) }
        .to raise_error(described_class::Refused, /not path data/)
      expect { described_class.run(caller_for, shapes: [{ "type" => "path", "d" => "M0 0 L9 9", "color" => "none" }]) }
        .to raise_error(described_class::Refused, /color or a fill_color/)
    end

    it "moves nothing and tells no overlap with layout exact" do
      done = described_class.run(caller_for, layout: "exact", shapes: [
        { "id" => "wheel", "type" => "ellipse", "x" => 400, "y" => 400, "w" => 200, "h" => 200 },
        { "id" => "hub", "type" => "ellipse", "x" => 350, "y" => 480, "w" => 100, "h" => 40 },
        { "id" => "spoke", "type" => "line", "x1" => 300, "y1" => 500, "x2" => 700, "y2" => 500 }
      ])
      shapes = shapes_of(done[:item]).to_h { |sh| [sh["id"], sh] }
      expect(shapes["wheel"]).to include("x" => 400.0, "y" => 400.0)
      expect(shapes["hub"]).to include("x" => 350.0, "y" => 480.0)
      expect(done[:adjusted]).to eq([])
      expect(done[:issues]).to eq([])
    end

    it "tells the shapes it had no time to move, and leaves them where they were given" do
      described_class.run(caller_for, shapes: [{ "id" => "mine", "type" => "rect", "x" => 400, "y" => 400, "w" => 200, "h" => 100 }])
      stub_const("#{described_class}::TIDY_SECONDS", -1.0)
      done = described_class.run(caller_for, shapes: [{ "id" => "n", "type" => "box", "x" => 450, "y" => 420 }])
      expect(done[:issues]).to include("n was not moved off what it covers: no time left")
      expect(shapes_of(done[:item]).find { |sh| sh["id"] == "n" }).to include("x" => 450.0, "y" => 420.0)
    end

    it "routes a joined arrow round a box in its way, and tells a straight one that goes through it" do
      row = [{ "id" => "a", "type" => "box", "x" => 100, "y" => 100, "text" => "A" },
             { "id" => "b", "type" => "box", "x" => 500, "y" => 100, "text" => "B" },
             { "id" => "c", "type" => "box", "x" => 900, "y" => 100, "text" => "C" },
             { "id" => "ac", "type" => "arrow", "from" => "a", "to" => "c" },
             { "id" => "st", "type" => "arrow", "from" => "a", "to" => "c", "route" => "straight", "text" => "direct" }]
      out = JSON.parse(MonadicSharedTools::WorkbenchTools.draw(caller_for, shapes: JSON.generate(row), remove: nil,
                                                                           new_whiteboard: false, layout: nil))
      expect(out["issues"]).to eq(["st goes through b"])
      shapes = shapes_of(described_class.run(caller_for, shapes: [], remove: ["nothing"])[:item]).to_h { |sh| [sh["id"], sh] }
      expect(shapes["ac"]).to include("route" => "elbow")
      expect(shapes["st"]).to include("route" => "straight", "text" => "direct", "size" => 40)
    end
  end

  it "describes the tool whole, from the board to deleting a message" do
    text = Monadic::Workbench::DrawTool::DESCRIPTION
    expect(text).to start_with("Draw on the whiteboard open in Now on the work screen")
    expect(text).to include("one is open at a time")
    expect(text).to include('give layout "right"')
    sizes = Monadic::Workbench::Whiteboard::SIZES
    expect(text).to include("size (#{sizes[0..-2].join(', ')} or #{sizes.last})")
    expect(text).to end_with("what was there before stays.")
  end

  it "refuses what it cannot draw, and draws nothing of it" do
    expect { described_class.run(caller_for, shapes: "[{") }.to raise_error(described_class::Refused, /not valid JSON/)
    expect { described_class.run(caller_for, shapes: nil) }.to raise_error(described_class::Refused, /give shapes/)
    expect { described_class.run(nil, shapes: diagram) }.to raise_error(described_class::Refused)
    item = described_class.run(caller_for, shapes: [{ "id" => "a", "type" => "box", "x" => 1, "y" => 1, "w" => 9, "h" => 9 }])[:item]
    expect do
      described_class.run(caller_for, shapes: [{ "type" => "box", "x" => 1, "y" => 1, "w" => 9, "h" => 9 },
                                               { "type" => "arrow", "from" => "a", "to" => "nowhere" }])
    end.to raise_error(described_class::Refused, /to names no shape/)
    expect(shapes_of(item).map { |s| s["id"] }).to eq(["a"])
  end

  it "makes no board for shapes it cannot draw, so the next call makes one" do
    expect { described_class.run(caller_for, shapes: [{ "type" => "star", "x" => 1, "y" => 1 }]) }
      .to raise_error(described_class::Refused, /unknown type/)
    expect(Monadic::Workbench::Board.existing(chat)&.open_whiteboard_item).to be_nil
    expect(Dir.glob(File.join(@data, "**", "*.wb.json"))).to be_empty
    done = described_class.run(caller_for, shapes: [{ "id" => "a", "type" => "box", "x" => 1, "y" => 1, "w" => 9, "h" => 9 }],
                                           new_board: true)
    expect(done[:made]).to be(true)
    expect(shapes_of(done[:item]).map { |s| s["id"] }).to eq(["a"])
  end

  it "makes no board for a new whiteboard whose shapes are not JSON or have no place" do
    boxes = %w[a b c].map { |id| { "type" => "box", "text" => id, "fill" => "light", "color" => "red", "size" => 32, "id" => id } }
    quoted = "[#{boxes.map { |b| "{#{b.map { |k, v| "'#{k}': #{v.is_a?(String) ? "'#{v}'" : v}" }.join(', ')}}" }.join(', ')}]"
    expect { described_class.run(caller_for, shapes: quoted, new_board: true) }
      .to raise_error(described_class::Refused, "shapes is not valid JSON")
    expect { described_class.run(caller_for, shapes: JSON.generate(boxes), new_board: true) }
      .to raise_error(described_class::Refused, /a number is out of range/)
    expect(Monadic::Workbench::Board.existing(chat)&.open_whiteboard_item).to be_nil
    expect(Dir.glob(File.join(@data, "**", "*.wb.json"))).to be_empty
  end

  it "makes no board to remove shapes from" do
    expect { described_class.run(caller_for, remove: ["a"]) }.to raise_error(described_class::Refused, /no whiteboard is open/)
    expect(Dir.glob(File.join(@data, "**", "*.wb.json"))).to be_empty
  end

  it "takes the board it made off again when the drawing on it is refused" do
    allow(whiteboard).to receive(:edit).and_raise(whiteboard::Refused, "the whiteboard is too large")
    expect { described_class.run(caller_for, shapes: diagram) }.to raise_error(described_class::Refused, /too large/)
    board = Monadic::Workbench::Board.existing(chat)
    expect(board.open_whiteboard_item).to be_nil
    expect(board.snapshot[:items]).to be_empty
    expect(Dir.glob(File.join(@data, "**", "*.wb.json"))).to be_empty
    expect(Monadic::Workbench::Made.pending(request_id)).to be_empty
    allow(whiteboard).to receive(:edit).and_call_original
    expect(described_class.run(caller_for, shapes: diagram)[:made]).to be(true)
  end

  it "draws on a board whose file the shared mount names \"(deleted)\" right after it is replaced" do
    renamed = false
    allow(Monadic::Utils::SharedFs).to receive(:write_new).and_wrap_original do |original, *args, **opts, &block|
      original.call(*args, **opts, &block).tap { renamed = true if opts.fetch(:replace, true) }
    end
    allow(Monadic::Workspace::SharedFolderPreview).to receive(:opened_path).and_wrap_original do |original, io|
      opened = original.call(io)
      next opened unless renamed

      renamed = false
      "#{opened} (deleted)"
    end
    done = described_class.run(caller_for, shapes: diagram, new_board: true)
    board = Monadic::Workbench::Board.existing(chat)
    item = board.item(done[:item]["id"])
    bytes = board.file_read(item["id"], sha256: item.dig("file", "sha256"))[:bytes]
    expect(JSON.parse(bytes)["shapes"].map { |s| s["id"] }).to eq(%w[order ship link])
  end

  it "keeps the board's version and its file together when the new version cannot be taken" do
    item = described_class.run(caller_for, shapes: diagram)[:item]
    board = Monadic::Workbench::Board.existing(chat)
    refused = false
    allow(Monadic::Workbench::FileItem).to receive(:entry_for).and_wrap_original do |original, *args, **opts|
      next original.call(*args, **opts) if refused

      refused = true
      raise Monadic::Workbench::FileItem::Refused, "the file is not where it was checked"
    end
    expect { described_class.run(caller_for, shapes: [{ "id" => "more", "type" => "box", "x" => 900, "y" => 600 }]) }
      .to raise_error(described_class::Refused, /not where it was checked/)
    now = board.item(item["id"])
    bytes = board.file_read(now["id"], sha256: now.dig("file", "sha256"))[:bytes]
    expect(JSON.parse(bytes)["shapes"].map { |s| s["id"] }).to eq(%w[order ship link])
    expect(now.dig("file", "sha256")).to eq(item.dig("file", "sha256"))
    expect(Monadic::Workbench::FileItem.status(now["file"])).to eq("ok")
    expect(board.open_whiteboard_item).not_to be_nil
  end

  it "takes off what a deleted message added, and leaves what it did not add" do
    done = described_class.run(caller_for, shapes: diagram)
    path = done[:item].dig("file", "path")
    # A shape the message did not add (as an older board may hold).
    File.write(File.join(@data, path), JSON.generate(JSON.parse(File.read(File.join(@data, path)))
      .merge("shapes" => kept(path) + [{ "id" => "mine", "type" => "line", "x1" => 0, "y1" => 0, "x2" => 9, "y2" => 9 }])))
    Monadic::Workbench::Board.existing(chat).add_file(path: path, origin: caller_for.origin, epoch: epoch, wait: 0)
    drawn = described_class.clean(described_class.seal(request_id))
    expect(described_class.undo(chat, drawn, app_name: "ChatOpenAI")).to eq([path])
    expect(kept(path).map { |s| s["id"] }).to eq(["mine"])
  end

  it "takes off what a message drew when the message is deleted, and keeps it in the history" do
    path = described_class.run(caller_for, shapes: diagram)[:item].dig("file", "path")
    message = { "mid" => "m1", "role" => "assistant", "text" => "Here",
                described_class::KEY => described_class.clean(described_class.seal(request_id)) }
    kept_message = Monadic::History::Serializer.message(message)
    expect(kept_message[described_class::KEY]).to eq([{ "path" => path, "ids" => %w[order ship link] }])
    editor = Class.new { include WebSocketHelper }.new
    rack_session = { Monadic::Workspace::Chats::SESSION_KEY => chat, parameters: { "app_name" => "ChatOpenAI" } }
    editor.take_off_drawn(rack_session, kept_message)
    expect(kept(path)).to eq([])
  end

  it "leaves what a deleted message drew when the user chose to keep it" do
    path = described_class.run(caller_for, shapes: diagram)[:item].dig("file", "path")
    message = { "mid" => "m1", "role" => "assistant", "text" => "Here",
                described_class::KEY => described_class.clean(described_class.seal(request_id)) }
    editor = Class.new { include WebSocketHelper }.new
    allow(editor).to receive(:send_or_broadcast)
    rack_session = { Monadic::Workspace::Chats::SESSION_KEY => chat, parameters: { "app_name" => "ChatOpenAI" },
                     messages: [message] }
    Thread.current[:rack_session] = rack_session
    message["app_name"] = "ChatOpenAI"
    allow(WebSocketHelper).to receive(:while_live).and_yield
    editor.handle_delete_message(nil, { "mid" => "m1", "keep_drawn" => true })
    expect(rack_session[:messages]).to eq([])
    expect(kept(path).map { |s| s["id"] }).to eq(%w[order ship link])
  ensure
    Thread.current[:rack_session] = nil
  end

  it "takes off what a reply drew when it ends without a message" do
    path = described_class.run(caller_for, shapes: diagram)[:item].dig("file", "path")
    described_class.close(request_id)
    expect(kept(path)).to eq([])
    expect(described_class.seal(request_id)).to eq([])
  end

  it "keeps of a message's record only whiteboards of the chat folders with ids" do
    folder = "#{Monadic::Workspace::Folders::ROOT_DIRNAME}/c1"
    expect(described_class.clean([{ "path" => "#{folder}/whiteboards/whiteboard-1.wb.json", "ids" => ["a", "bad id", 3] },
                                  { "path" => "/etc/passwd", "ids" => ["a"] },
                                  { "path" => "#{folder}/notes.md", "ids" => ["a"] },
                                  { "path" => "#{folder}/whiteboards/whiteboard-2.wb.json", "ids" => [] },
                                  "nothing"]))
      .to eq([{ "path" => "#{folder}/whiteboards/whiteboard-1.wb.json", "ids" => ["a"] }])
    expect(described_class.clean("x")).to be_nil
  end

  describe "the chat's whiteboard closed before" do
    let(:board) { Monadic::Workbench::Board.for(chat) }

    # The user drew one shape on the chat's board, and closed it.
    def closed_board
      board.end_reply(request_id)
      item = whiteboard.create(chat, app_name: "ChatOpenAI", origin: user, epoch: epoch)
      whiteboard.save(chat, item_id: item["id"], version: item.dig("file", "sha256"), app_name: "ChatOpenAI",
                            data: { "shapes" => [{ "id" => "u1", "type" => "rect", "x" => 5, "y" => 5, "w" => 50, "h" => 50 }] },
                            origin: user, epoch: epoch)
      board.accept(item_id: item["id"], action: "remove", operation_id: "op-#{SecureRandom.hex(6)}", epoch: epoch,
                   sha256: board.item(item["id"]).dig("file", "sha256"))
      board.begin_reply(request_id)
      item
    end

    it "is opened again for the AI, with what was on it, and the AI is told who drew it" do
      item = closed_board
      %w[false true].each_with_index do |fresh, i|
        if i.positive?
          board.end_reply(request_id)
          open = board.open_whiteboard_item[:id]
          board.accept(item_id: open, action: "remove", operation_id: "op-#{SecureRandom.hex(6)}", epoch: epoch,
                       sha256: board.item(open).dig("file", "sha256"))
          board.begin_reply(request_id)
        end
        out = JSON.parse(MonadicSharedTools::WorkbenchTools.draw(caller_for, shapes: [{ "id" => "a#{i}", "type" => "box",
                                                                                         "x" => 300, "y" => 300 }],
                                                                       remove: nil, new_whiteboard: fresh))
        expect(out["name"]).to eq(File.basename(item.dig("file", "path")))
        expect(out).not_to have_key("new_whiteboard")
        expect(out["whiteboard_opened_again"]).to eq(
          "note" => MonadicSharedTools::WorkbenchTools::REOPENED_NOTE,
          "shapes_already_on_it" => { "by_user" => 1, "by_you" => i }
        )
        expect(kept(item.dig("file", "path")).map { |sh| sh["id"] }).to include("u1", "a#{i}")
      end
      # Not one the reply made: deleting its message leaves the board.
      expect(Monadic::Workbench::Made.pending(request_id)).to eq([])
    end

    it "keeps the board when nothing could be drawn on it" do
      item = closed_board
      allow(whiteboard).to receive(:edit).and_raise(Monadic::Workbench::Whiteboard::Refused, "no")
      expect { described_class.run(caller_for, shapes: [{ "id" => "z", "type" => "box", "x" => 1, "y" => 1 }]) }
        .to raise_error(described_class::Refused)
      expect(File.file?(File.join(@data, item.dig("file", "path")))).to be(true)
    end

    it "tells the model to ask the user before starting from a blank board" do
      expect(Monadic::Workbench::DrawTool::DESCRIPTION).to include("To start from a blank board, ask the user first")
      expect(MonadicSharedTools::WorkbenchTools::REOPENED_NOTE).to include("ask the user first")
    end
  end

  it "answers the tool with what it drew, or why nothing was" do
    out = JSON.parse(MonadicSharedTools::WorkbenchTools.draw(caller_for, shapes: diagram, remove: nil, new_whiteboard: false))
    expect(out).to eq("status" => "drawn", "name" => "whiteboard-1.wb.json", "added" => %w[order ship link],
                      "new_whiteboard" => true)
    more = JSON.parse(MonadicSharedTools::WorkbenchTools.draw(caller_for, shapes: [{ "id" => "y", "type" => "box", "x" => 1,
                                                                                     "y" => 1, "w" => 9, "h" => 9 }],
                                                                    remove: nil, new_whiteboard: false))
    expect(more).not_to have_key("new_whiteboard")
    again = MonadicSharedTools::WorkbenchTools.draw(caller_for, shapes: [{ "id" => "x", "type" => "box", "x" => 1,
                                                                            "y" => 1, "w" => 9, "h" => 9 }],
                                                              remove: nil, new_whiteboard: "true")
    expect(again).to start_with("❌").and include("open in Now")
    expect(MonadicSharedTools::WorkbenchTools.draw(caller_for, shapes: "", remove: nil, new_whiteboard: false))
      .to start_with("❌ Nothing was drawn")
  end

  # A live conversation opens no reply on the work screen.
  describe "in a voice turn" do
    let(:spoken) { Monadic::Workspace::Ids.generate(:chat) }
    let(:voice) do
      Monadic::Workbench::Caller.new(chat_id: spoken, epoch: Monadic::Workspace::Chats.epoch(spoken),
                                     request_id: Monadic::Workspace::Ids.generate(:request), session: session,
                                     tab: "tab-1", generation: 1, voice: true)
    end
    let(:house) { [{ "type" => "box", "id" => "house", "x" => 100, "y" => 100, "w" => 200, "h" => 200 }] }
    let(:board) { Monadic::Workbench::Board.for(spoken) }

    it "draws on a new whiteboard, open in Now, when none is open" do
      done = described_class.run(voice, shapes: house)
      expect(done).to include(made: true, added: ["house"])
      expect(board.item(done[:item]["id"])).to include("place" => "current")
      expect(shapes_of(done[:item]).map { |shape| shape["id"] }).to eq(["house"])
    end

    it "draws on the same whiteboard in a later turn" do
      first = described_class.run(voice, shapes: house)
      later = voice.dup.tap { |one| one.request_id = Monadic::Workspace::Ids.generate(:request) }
      again = described_class.run(later, shapes: [{ "type" => "ellipse", "id" => "tree", "x" => 600, "y" => 100 }])
      expect(again).to include(made: false, added: ["tree"])
      expect(again[:item]["id"]).to eq(first[:item]["id"])
    end

    it "opens the chat's whiteboard again as it was left" do
      first = described_class.run(voice, shapes: house)
      board.accept(item_id: first[:item]["id"], action: "remove", operation_id: "clear-board-1", epoch: voice.epoch,
                   sha256: first[:item].dig("file", "sha256"))
      expect(board.open_whiteboard_item).to be_nil
      again = described_class.run(voice, shapes: [{ "type" => "ellipse", "id" => "tree", "x" => 600, "y" => 100 }])
      expect(again).to include(made: false, reopened: { "ai" => 1 })
      expect(board.item(again[:item]["id"])).to include("place" => "current")
    end

    it "brings the closed whiteboard into Now when its file is shown further down" do
      first = described_class.run(voice, shapes: house)
      path = first[:item].dig("file", "path")
      board.accept(item_id: first[:item]["id"], action: "remove", operation_id: "clear-board-1", epoch: voice.epoch,
                   sha256: first[:item].dig("file", "sha256"))
      shown, = board.add_file(path: path, origin: voice.origin, epoch: voice.epoch)
      expect(board.item(shown["id"])).to include("place" => "latest", "frozen" => true)
      again = described_class.run(voice.dup.tap { |one| one.request_id = Monadic::Workspace::Ids.generate(:request) },
                                  shapes: [{ "type" => "ellipse", "id" => "tree", "x" => 600, "y" => 100 }], new_board: true)
      expect(board.item(again[:item]["id"])).to include("place" => "current")
    end

    it "leaves the files where they are when it takes the place of a page or a whiteboard" do
      File.write(File.join(@data, "notes.md"), "notes")
      file, = board.add_file(path: "notes.md", origin: voice.origin, epoch: voice.epoch)
      later = voice.dup.tap { |one| one.request_id = Monadic::Workspace::Ids.generate(:request) }
      %w[url whiteboard].each do |kind|
        slot = board.reserve_slot(kind, origin: later.origin, epoch: later.epoch)
        expect(board.item(file["id"])["place"]).to eq("latest")
        board.release_slot(kind, slot)
        expect(board.item(file["id"])["place"]).to eq("latest")
      end
    end

    it "leaves a file put again where it is" do
      File.write(File.join(@data, "notes.md"), "notes")
      file, = board.add_file(path: "notes.md", origin: voice.origin, epoch: voice.epoch)
      expect(board.item(file["id"])["place"]).to eq("latest")
      again, added = board.add_file(path: "notes.md", origin: voice.origin, epoch: voice.epoch)
      expect([again["id"], added]).to eq([file["id"], false])
      expect(board.item(file["id"])["place"]).to eq("latest")
    end

    it "leaves the files where they are" do
      File.write(File.join(@data, "notes.md"), "notes")
      file, = board.add_file(path: "notes.md", origin: voice.origin, epoch: voice.epoch)
      place = board.item(file["id"])["place"]
      later = voice.dup.tap { |one| one.request_id = Monadic::Workspace::Ids.generate(:request) }
      described_class.run(later, shapes: house)
      expect(board.item(file["id"])["place"]).to eq(place)
    end
  end
end
