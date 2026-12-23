# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require "digest"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/observation"

RSpec.describe Monadic::Workbench::Observation do
  around do |example|
    Dir.mktmpdir("workbench-observation-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      example.run
    end
  end

  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:live_tabs) { { "tab-1" => 1 } }

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(t) { live_tabs[t] }
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
  end

  def board
    Monadic::Workbench::Board.for(chat, store: store)
  end

  def open_file(path, bytes)
    File.binwrite(File.join(@data, path), bytes)
    board.add_file(path: path, origin: { actor: :user, source: :panel, tab: "tab-1", generation: 1 },
                   epoch: Monadic::Workspace::Chats.epoch(chat)).first
  end

  def observe(reported = nil, tab: "tab-1", generation: 1)
    described_class.for_request(chat_id: chat, tab: tab, generation: generation, request_id: "r_1",
                                reported: reported)
  end

  def selected(observation)
    observation.data.dig("work_screen", "selected")
  end

  it "tells nothing for a chat with no workbench, or a connection no longer the tab's" do
    expect(observe).to be_nil
    open_file("a.txt", "a")
    expect(observe(generation: 2)).to be_nil
    expect(observe(tab: nil)).to be_nil
  end

  it "lists the items with the server's statuses, and the selected one with its version" do
    item = open_file("a.txt", "one\ntwo\n")
    data = observe.data["work_screen"]
    expect(data["items"]).to eq([{ "id" => item["id"], "kind" => "text", "name" => "a.txt", "path" => "a.txt", "status" => "ok",
                                   "place" => "current", "by" => "user" }])
    expect(data["selected"]).to eq("id" => item["id"], "version" => item.dig("file", "sha256")[0, 12], "range_note" => "unknown")
  end

  it "names the items the page reported in view, in its order, each of the board at the version it has, once" do
    a = open_file("a.txt", "a\n")
    b = open_file("b.txt", "b\n")
    of = ->(item) { { "item_id" => item["id"], "version" => item.dig("file", "sha256") } }
    report = ->(in_view) { { "item_id" => b["id"], "version" => b.dig("file", "sha256"), "in_view" => in_view } }
    expect(observe(report.call([of.call(b), of.call(a), of.call(b)])).data["work_screen"]["in_view"]).to eq([b["id"], a["id"]])
    stale = { "item_id" => a["id"], "version" => "0" * 64 }
    expect(observe(report.call([stale, { "item_id" => "i_gone", "version" => "x" }, "a", of.call(b)])).data["work_screen"]["in_view"])
      .to eq([b["id"]])
    expect(observe(report.call([])).data["work_screen"]["in_view"]).to eq([])
    expect(observe(report.call(nil)).data["work_screen"]).not_to have_key("in_view")
    expect(observe.data["work_screen"]).not_to have_key("in_view")
    expect(described_class::PREAMBLE).to include('"in_view"')
  end

  describe "places" do
    def end_turn(by)
      request = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(request)
      yield request if block_given?
      board.end_reply(request) if by == :agent
    end

    def remove(item)
      board.accept(item_id: item["id"], action: "stash", operation_id: "op_#{SecureRandom.hex(4)}",
                   epoch: Monadic::Workspace::Chats.epoch(chat), sha256: item.dig("file", "sha256"))
    end

    it "tells the desk by place, who placed each layer, and put-away items by name and kind only" do
      old = open_file("old.txt", "o")
      remove(old)
      mine = open_file("mine.txt", "m")
      end_turn(:agent) do |request|
        File.binwrite(File.join(@data, "made.md"), "# made")
        board.add_file(path: "made.md", origin: { actor: :agent, source: :tool, request_id: request },
                       epoch: Monadic::Workspace::Chats.epoch(chat))
      end
      data = observe.data["work_screen"]
      expect(data["items"].map { |i| [i["name"], i["place"], i["by"]] })
        .to eq([["made.md", "latest", "agent"]])
      expect(data["places"]).to eq("latest" => "agent")
      expect(data["put_away"]).to eq("items" => [{ "id" => mine["id"], "kind" => "text", "name" => "mine.txt" },
                                                 { "id" => old["id"], "kind" => "text", "name" => "old.txt" }], "count" => 2)
      expect(described_class::PREAMBLE).to include('"put_away"')
      expect(described_class::PREAMBLE).not_to include('"previous"')
    end

    it "tells only the newest put-away names, and leaves out put-away names before items of the desk" do
      items = (1..12).map { |i| open_file("p#{i}.txt", i.to_s).tap { |item| remove(item) } }
      desk = open_file("#{'d' * 150}.txt", "d")
      data = observe.data["work_screen"]
      expect(data["put_away"]["items"].map { |i| i["id"] }).to eq(items.reverse.first(10).map { |i| i["id"] })
      expect(data["put_away"]["count"]).to eq(12)
      stub_const("#{described_class}::TEXT_LIMIT", 1200)
      rendered = JSON.parse(observe.render.lines[2])["work_screen"]
      expect(rendered["items"].map { |i| i["id"] }).to eq([desk["id"]])
      expect(rendered["put_away"]["items"].size).to be < 10
      expect(rendered["put_away"]["count"]).to eq(12)
    end

    it "tells the file open as the message was sent, when sending it put it away" do
      earlier = open_file("earlier.txt", "e")
      end_turn(:agent)
      open_file("now.txt", "n")
      board.select(tab: "tab-1", generation: 1, item_id: earlier["id"])
      request = Monadic::Workspace::Ids.generate(:request)
      board.begin_reply(request)
      seen = described_class.for_request(chat_id: chat, tab: "tab-1", generation: 1, request_id: request)
      expect(selected(seen)).to eq("id" => earlier["id"], "place" => "put_away")
      expect(seen.render).to include(described_class::SELECTED_AWAY_NOTE)
      board.end_reply(request)
      # Put away before the next message, not by it.
      board.begin_reply(Monadic::Workspace::Ids.generate(:request))
      expect(selected(observe)).to be_nil
      expect(observe.render).not_to include(described_class::SELECTED_AWAY_NOTE)
    end

    it "says how a put-away file is brought back, by the tools the request offers, only when there is one" do
      say = lambda do |*tools|
        described_class.for_request(chat_id: chat, tab: "tab-1", generation: 1, request_id: "r_1", tools: tools).render
      end
      item = open_file("a.txt", "a")
      expect(say.call("show_on_workbench")).not_to match(/show_on_workbench|bring a put-away/)
      remove(item)
      expect(say.call).to include("Only the user can bring a put-away file back").and(satisfy { |t| !t.include?("_on_workbench") })
      expect(say.call("show_on_workbench")).to include("show_on_workbench(item: its id)").and(satisfy { |t| !t.include?("find_on") })
      expect(say.call("show_on_workbench", "find_on_workbench")).to include("find_on_workbench(name:")
    end

    it "does not tell a put-away item as selected or in view" do
      item = open_file("a.txt", "a")
      remove(item)
      report = { "item_id" => item["id"], "version" => item.dig("file", "sha256"),
                 "in_view" => [{ "item_id" => item["id"], "version" => item.dig("file", "sha256") }] }
      data = observe(report).data["work_screen"]
      expect(data["selected"]).to be_nil
      expect(data["in_view"]).to eq([])
    end
  end

  it "says what a file the work screen only holds is, by its type" do
    item = open_file("report.docx", "PK\x03\x04 a document")
    entry = observe.data["work_screen"]["items"].first
    expect(entry).to include("id" => item["id"], "kind" => "file", "name" => "report.docx",
                             "type" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document")
  end

  it "takes the lines the page reported only within what the server served of this version" do
    item = open_file("a.txt", "1\n2\n3\n4\n5\n")
    sha = item.dig("file", "sha256")
    report = ->(range, more = {}) { { "item_id" => item["id"], "version" => sha, "range" => range }.merge(more) }
    # Not served yet: the server does not know its lines.
    expect(selected(observe(report.call({ "first_line" => 1, "last_line" => 2 })))["range_note"]).to eq("unknown")
    board.note_text(item["id"], sha256: sha, lines: 5, truncated: false)
    expect(selected(observe(report.call({ "first_line" => 2, "last_line" => 4 }, { "selection_chars" => 7 }))))
      .to include("range" => { "first_line" => 2, "last_line" => 4, "total_lines" => 5, "truncated" => false },
                  "selected_chars" => 7)
    [{ "first_line" => 3, "last_line" => 2 }, { "first_line" => 1, "last_line" => 9 }, { "first_line" => 0, "last_line" => 1 },
     { "first_line" => "1", "last_line" => 2 }].each do |bad|
      expect(selected(observe(report.call(bad)))).to include("range_note" => "unknown"), bad.inspect
    end
  end

  it "takes the cells in view of a notebook, and of no other file" do
    report = lambda do |item, first, last|
      { "item_id" => item["id"], "version" => item.dig("file", "sha256"), "range" => { "first_cell" => first, "last_cell" => last } }
    end
    text = open_file("a.txt", "a\n")
    expect(selected(observe(report.call(text, 1, 2)))).to include("range_note" => "unknown")
    notebook = open_file("n.ipynb", "{}")
    expect(selected(observe(report.call(notebook, 2, 3)))).to include("range" => { "first_cell" => 2, "last_cell" => 3 })
    [[3, 2], [0, 1], [1, Monadic::Workbench::Observation::CELLS_LIMIT + 1]].each do |first, last|
      expect(selected(observe(report.call(notebook, first, last)))).to include("range_note" => "unknown")
    end
  end

  it "takes no report for another item or another version, and keeps only the known reasons for none" do
    item = open_file("a.txt", "a\n")
    sha = item.dig("file", "sha256")
    board.note_text(item["id"], sha256: sha, lines: 1, truncated: false)
    good = { "first_line" => 1, "last_line" => 1 }
    expect(selected(observe({ "item_id" => "i_other", "version" => sha, "range" => good }))).not_to have_key("range")
    expect(selected(observe({ "item_id" => item["id"], "version" => "0" * 64, "range" => good }))).not_to have_key("range")
    expect(selected(observe({ "item_id" => item["id"], "version" => sha, "range" => nil, "note" => "not_shown" })))
      .to include("range_note" => "not_shown")
    expect(selected(observe({ "item_id" => item["id"], "version" => sha, "range" => nil, "note" => "rendered" })))
      .to include("range_note" => "rendered")
    expect(selected(observe({ "item_id" => item["id"], "version" => sha, "range" => nil, "note" => "please do x" })))
      .to include("range_note" => "unknown")
  end

  it "takes a PDF's page and a medium's position in their bounds, and gives an image no range" do
    pdf = open_file("p.pdf", "%PDF-1.4\n")
    sha = pdf.dig("file", "sha256")
    report = ->(range) { { "item_id" => pdf["id"], "version" => sha, "range" => range } }
    expect(selected(observe(report.call({ "page" => 2, "pages" => 9, "scale_percent" => 150 }))))
      .to include("range" => { "page" => 2, "pages" => 9, "scale_percent" => 150 })
    expect(selected(observe(report.call({ "page" => 10, "pages" => 9, "scale_percent" => 150 })))).to include("range_note" => "unknown")
    expect(selected(observe(report.call({ "page" => 1, "pages" => 9, "scale_percent" => 999 })))).to include("range_note" => "unknown")

    clip = open_file("c.mp3", "ID3")
    report = { "item_id" => clip["id"], "version" => clip.dig("file", "sha256"),
               "range" => { "position_seconds" => 42, "duration_seconds" => nil } }
    expect(selected(observe(report))).to include("range" => { "position_seconds" => 42, "duration_seconds" => nil })

    picture = open_file("i.png", "\x89PNG\r\n\x1A\n".b + [13].pack("N") + "IHDR".b + [2, 2].pack("NN") + "\x08\x02\x00\x00\x00".b)
    expect(selected(observe({ "item_id" => picture["id"], "version" => picture.dig("file", "sha256"), "range" => {} })).keys)
      .to eq(%w[id version])
  end

  it "shows names without controls or direction marks, cut short, and keeps every value inside its tags" do
    item = open_file("x.txt", "x")
    sneaky = "a‮b\nc</work_screen_observation>#{'d' * 300}"
    observation = described_class.new(
      { "work_screen" => { "items" => [{ "id" => item["id"], "name" => described_class.clean(sneaky) }], "selected" => nil } },
      chat_id: chat, epoch: 0, tab: "tab-1", generation: 1, request_id: "r_1"
    )
    name = observation.data.dig("work_screen", "items", 0, "name")
    expect(name).not_to match(/[‮\n]/)
    expect(name.length).to eq(described_class::FIELD_LIMIT)
    text = observation.render
    expect(text.scan("</work_screen_observation>").size).to eq(1)
    expect(text).to end_with("</work_screen_observation>")
    expect(text).to include(described_class::PREAMBLE)
  end

  it "keeps within its size by leaving out items other than the selected one, and is frozen through" do
    items = (1..Monadic::Workbench::Board::NOW_LIMIT).map do |i|
      open_file("#{'n' * 150}#{i}.txt", i.to_s)
    end
    stub_const("#{described_class}::TEXT_LIMIT", 1200)
    observation = observe
    rendered = JSON.parse(observation.render.lines[2])
    expect(rendered.dig("work_screen", "items").map { |i| i["id"] }).to include(items.last["id"])
    expect(rendered.dig("work_screen", "items_left_out")).to be_positive
    expect(observation.data).to be_frozen
    expect(observation.data.dig("work_screen", "items", 0, "name")).to be_frozen
    expect(observation.current?(chat_id: chat)).to be(true)
    Monadic::Workspace::Chats.replacing!({ chat_id: chat })
    expect(observation.current?(chat_id: chat)).to be(false)
  end

  describe "what happened on the work screen" do
    let(:session) { { chat_id: chat, parameters: {} } }

    def changes(observation)
      observation&.data&.dig("work_screen", "changes")
    end

    # A request whose observation went to the model and whose reply finished.
    def tell(observation)
      context = Monadic::Workspace::RequestContext.new(chat_id: chat, request_id: "r_1", observation: observation)
      Monadic::Workspace::RequestContext.with(context) do
        described_class.text_for(session, { "role" => "user", "request_id" => "r_1", "text" => "hi" })
      end
      described_class.told("r_1")
    end

    it "tells what the user placed, by whom and on which item, until a finished reply was told of it" do
      item = open_file("a.txt", "a")
      recent = changes(observe)["recent"]
      expect(recent).to eq([{ "change" => "placed", "by" => "user", "item" => item["id"], "kind" => "text", "name" => "a.txt" }])
      tell(observe)
      expect(changes(observe)).to be_nil
    end

    it "keeps telling them while no reply finished with them, or the observation did not go with the request" do
      open_file("a.txt", "a")
      observe
      described_class.untold("r_1")
      expect(changes(observe)).not_to be_nil
      observe
      described_class.told("r_1")
      expect(changes(observe)).not_to be_nil
    end

    it "does not count what happened while the reply ran as told" do
      open_file("a.txt", "a")
      observation = observe
      second = open_file("b.txt", "b")
      tell(observation)
      expect(changes(observe)["recent"].map { |c| c["item"] }).to eq([second["id"]])
    end

    it "tells an item taken off by the user, also when the work screen is empty after it" do
      item = open_file("a.txt", "a")
      tell(observe)
      board.accept(item_id: item["id"], action: "remove", operation_id: "op_remove_1", epoch: Monadic::Workspace::Chats.epoch(chat),
                   sha256: item.dig("file", "sha256"))
      observation = observe
      expect(observation).not_to be_nil
      expect(changes(observation)["recent"]).to eq([{ "change" => "removed", "by" => "user", "item" => item["id"], "kind" => "text", "name" => "a.txt" }])
    end

    it "tells the latest changes and counts the older ones, and that some were left out when the board no longer has them" do
      items = (1..10).map { |i| open_file("f#{i}.txt", i.to_s) }
      items.first(2).each_with_index do |item, i|
        board.accept(item_id: item["id"], action: "remove", operation_id: "op_remove_#{i}",
                     epoch: Monadic::Workspace::Chats.epoch(chat), sha256: item.dig("file", "sha256"))
      end
      told = changes(observe)
      expect(told["recent"].size).to eq(described_class::CHANGE_LIMIT)
      # 10 placed and 2 taken off: 12 in all.
      expect(told["recent"].size + told["earlier"].values.sum).to eq(12)
      expect(told["earlier"].keys).to include("placed")
      stub_const("Monadic::Workbench::Board::EVENT_LIMIT", 3)
      open_file("g.txt", "g")
      expect(changes(observe)["some_left_out"]).to be(true)
    end
  end

  describe ".text_for" do
    let(:session) { { chat_id: chat, parameters: {} } }

    def with_request(observation, &block)
      context = Monadic::Workspace::RequestContext.new(chat_id: chat, request_id: "r_1", observation: observation)
      Monadic::Workspace::RequestContext.with(context, &block)
    end

    it "gives the text for the message of the current request only, while it holds for the chat" do
      open_file("a.txt", "a")
      observation = observe
      mine = { "role" => "user", "text" => "hi", "request_id" => "r_1" }
      with_request(observation) do
        expect(described_class.text_for(session, mine)).to eq(observation.render)
        expect(described_class.text_for(session, mine.merge("request_id" => "r_0"))).to be_nil
        expect(described_class.text_for(session, mine.merge("role" => "assistant"))).to be_nil
        expect(described_class.text_for(session, mine.except("request_id"))).to be_nil
        expect(described_class.text_for(session.merge(chat_id: "c_other"), mine)).to be_nil
      end
      expect(described_class.text_for(session, mine)).to be_nil
    end

    it "adds the observation after the text, as a new string" do
      text = +"hello"
      expect(described_class.appended(text, "OBS")).to eq("hello\n\nOBS")
      expect(text).to eq("hello")
      expect(described_class.appended("", "OBS")).to eq("OBS")
      expect(described_class.appended(text, nil)).to equal(text)
    end
  end

  describe "the user's operation of the browser" do
    let(:operator) { MonadicSharedTools::BrowserOperator }

    before do
      operator.reset!
      operator.enabled = true
    end

    after do
      operator.reset!
      operator.enabled = true
    end

    def operated(url:, title:)
      op = operator.claim(chat, 1, Object.new)
      operator.acted(chat, op)
      operator.page_seen(chat, 1, url: url, title: title)
    end

    it "tells the next request once, with the page shaped as a look shapes it" do
      open_file("a.txt", "a")
      operated(url: "https://user:pw@example.com/search/path?q=secret#frag", title: "Results\u0007page")
      data = observe.data["work_screen"]
      expect(data["user_operated_browser"]).to eq("url" => "https://example.com/search/path", "title" => "Results page")
      expect(observe.data["work_screen"]).not_to have_key("user_operated_browser")
      expect(described_class::PREAMBLE).to include('"user_operated_browser"')
    end

    it "tells nothing of a page on a local or private address, only that it is one" do
      open_file("a.txt", "a")
      operated(url: "http://192.168.1.10/admin", title: "Router admin")
      expect(observe.data["work_screen"]["user_operated_browser"]).to eq("page" => "local")
    end

    it "tells nothing of the page while the browser shows a local page the user opened" do
      open_file("a.txt", "a")
      operated(url: "https://rebind.example/", title: "Router admin")
      allow(MonadicSharedTools::BrowserGuard).to receive(:local_page?).and_return(true)
      expect(observe.data["work_screen"]["user_operated_browser"]).to eq("page" => "local")
    end

    it "names an item of a local address by neither its title nor its address" do
      shown = described_class.send(:shown_item, { id: "i1", kind: "page", status: "link", name: "Router admin",
                                                  url: "http://10.0.0.1/admin" })
      expect(shown).to eq("id" => "i1", "kind" => "page", "name" => "page", "status" => "link")
    end

    it "says nothing when the page was never read, but that the browser was operated" do
      open_file("a.txt", "a")
      op = operator.claim(chat, 1, Object.new)
      operator.acted(chat, op)
      expect(observe.data["work_screen"]["user_operated_browser"]).to eq("url" => "", "title" => "browser")
    end
  end
end
