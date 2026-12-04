# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require "json"
require "base64"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/channel"
require_relative "../../../lib/monadic/workbench/look"
require_relative "../../../lib/monadic/workbench/look/record"

# A look at a video on the work screen: the one frame the tab's player shows
# now, as the tab draws it, with the player's time; nothing when the tab
# gives no frame, and nothing of a video the tab does not have open.
RSpec.describe "looking at a video on the work screen" do
  let(:capture) { Monadic::Workbench::Capture }
  let(:look) { Monadic::Workbench::Look }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:request_id) { Monadic::Workspace::Ids.generate(:request) }
  let(:session) { { chat_id: chat, messages: [] } }
  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:mp4) { "\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isom".b + ("x" * 2000) }

  around do |example|
    transport = capture.transport
    Dir.mktmpdir("workbench-look-video-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      example.run
    end
  ensure
    capture.transport = transport
    capture.reset!
  end

  before do
    capture.reset!
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(t) { t == "tab-1" ? 1 : nil }
    Monadic::Workbench::Look::Ledger.reset!
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
  end

  after { Monadic::Workspace::Ledger.clear_unsettled! }

  def png(width, height)
    "\x89PNG\r\n\x1A\n".b + [13].pack("N") + "IHDR".b + [width, height].pack("NN") + "\x08\x02\x00\x00\x00".b + "\x00" * 4
  end

  def board
    Monadic::Workbench::Board.for(chat, store: store)
  end

  def open_video(name = "clip.mp4")
    File.binwrite(File.join(@data, name), mp4)
    board.add_file(path: name, origin: { actor: :user, source: :panel, tab: "tab-1", generation: 1 },
                   epoch: Monadic::Workspace::Chats.epoch(chat)).first
  end

  def caller_for
    Monadic::Workbench::Caller.new(chat_id: chat, epoch: Monadic::Workspace::Chats.epoch(chat), request_id: request_id,
                                   session: session, tab: "tab-1", generation: 1)
  end

  def ledger
    Monadic::Workbench::Look::Ledger.find(chat, request_id)
  end

  # The tab's answer.
  def page(answer)
    capture.transport = lambda do |_tab, _generation, _chat, json|
      request = JSON.parse(json)
      @asked = request
      Thread.new { capture.reading(request["id"], 2) { answer } }
      true
    end
  end

  def frame(position: 83.47, duration: 754.2, width: 64, height: 36)
    { "range" => nil, "note" => nil, "image" => Base64.strict_encode64(png(width, height)),
      "crop" => { "x" => 0, "y" => 0, "width" => 640, "height" => 360, "sent_width" => width, "sent_height" => height },
      "position" => position, "duration" => duration }
  end

  def result(text)
    JSON.parse(text.to_s)
  end

  it "gives the frame the player shows now, with the player's time" do
    item = open_video
    page(frame)
    out = result(look.run(caller_for, scope: "visible"))
    expect(@asked).to include("item_id" => item["id"], "wants" => ["frame"])
    expect(out).to include("status" => "looked", "time_seconds" => 83.4)
    expect(out["item"]).to include("kind" => "video", "name" => "clip.mp4")
    expect(out["image"]).to eq("A picture of one frame of the video, at 01:23.4 of 12:34.2 on the user's player " \
                               "(the player's time) is attached after this result.")
    expect(out["note"]).to start_with("It is one frame, not the video.")
    observation = ledger.observations_with_content.first
    expect(observation.kind).to eq("video")
    expect(observation.image.source).to eq("workbench_capture")
    expect([observation.image.width, observation.image.height]).to eq([64, 36])
    expect(observation.caption).to include('"time_seconds":83.4')
  end

  it "gives the same look for the video named by its id while the tab has it open" do
    item = open_video
    page(frame(position: 0))
    out = result(look.run(caller_for, scope: "whole", item: item["id"]))
    expect(out["image"]).to include("at 00:00.0 of 12:34.2")
  end

  it "says the frame is withheld from a conversation that takes no images" do
    open_video
    page(frame)
    out = result(look.run(caller_for, scope: "visible", images: false))
    expect(out["image"]).to eq(look::NO_IMAGE)
    expect(out["time_seconds"]).to eq(83.4)
    expect(ledger.observations_with_content.first.image).to be_nil
  end

  it "looks at nothing when the player gives no frame or no time" do
    open_video
    [frame.except("image"), frame.merge("image_note" => "drawing").except("image"), frame.merge("position" => -1),
     frame.merge("position" => "83"), frame.except("position")].each do |answer|
      page(answer)
      out = look.run(caller_for, scope: "visible")
      expect(out).to start_with("❌ Nothing was looked at in the work screen (no_picture): the player gave no frame")
    end
    expect(ledger&.observations_with_content.to_a).to be_empty
  end

  it "looks at nothing when the player is not in view" do
    open_video
    page(frame.except("image").merge("image_note" => "not_in_view"))
    expect(look.run(caller_for, scope: "visible"))
      .to start_with("❌ Nothing was looked at in the work screen (not_shown): a video is looked at as the frame")
  end

  it "looks at nothing of a video the tab does not have open, without asking the page" do
    item = open_video
    open_video("other.mp4")
    capture.transport = ->(*) { raise "the page was asked" }
    out = look.run(caller_for, scope: "whole", item: item["id"])
    expect(out).to start_with("❌ Nothing was looked at in the work screen (not_shown): a video is looked at as the frame")
  end

  it "keeps a video look in the message's record" do
    look_entry = { "id" => "look_1", "kind" => "video", "state" => "sent", "name" => "clip.mp4" }
    expect(Monadic::Workbench::Look::Record.clean([look_entry]).first).to include("kind" => "video")
  end
end
