# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workspace/folders"
require_relative "../../../lib/monadic/workspace/jobs"
require_relative "../../../lib/monadic/workbench/channel"
require_relative "../../../lib/monadic/workbench/asset_server"

# The subtitles of a video on the work screen: kept for the video's version
# by the board, given to the page as an address of the work screen's own
# (ViewTokens), and served from the run folder of the chat's own folder only.
RSpec.describe "the subtitles of a video on the work screen" do
  around do |example|
    Dir.mktmpdir("workbench-subtitles-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      @data = File.realpath(@data)
      example.run
    end
  end

  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:ledger) { Monadic::Workspace::Ledger.new(File.join(@state, "ledger.json")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:origin) { { actor: :user, source: :panel, tab: "tab-1", generation: 1 } }
  let(:session) { { chat_id: chat, _ws_generation: 1, messages: [] } }
  let(:live) { ->(t) { t == "tab-1" ? 1 : nil } }
  let(:server) { Monadic::Workbench::AssetServer.new(->(_env) { [200, {}, ["app"]] }, live: live) }
  let(:mp4) { "\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isom".b + ("x" * 2000) }
  let(:vtt) { "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello there.\n" }

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = live
    Monadic::Workbench::ViewTokens.reset!
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Workspace::Ledger).to receive(:default).and_return(ledger)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
  end

  after { Monadic::Workspace::Ledger.clear_unsettled! }

  def board
    Monadic::Workbench::Board.for(chat, store: store)
  end

  def opened(name, bytes = mp4)
    File.binwrite(File.join(@data, name), bytes)
    board.add_file(path: name, origin: origin, epoch: Monadic::Workspace::Chats.epoch(chat)).first
  end

  # A run folder of chat_id's folder holding subtitles: their path.
  def kept_subtitles(chat_id = chat, body = vtt)
    folder = Monadic::Workspace::Folders.ensure_for_chat!(chat_id, app_name: "ChatOpenAI")
    job = Monadic::Workspace::Jobs.create!(folder[:workspace_id])
    File.write(File.join(job[:path], "transcript.vtt"), body)
    File.join(job[:relative], "transcript.vtt")
  end

  def addresses
    Monadic::Workbench::Channel.view(session, tab: "tab-1", generation: 1, live: live)["subtitles"]
  end

  def fetch(url)
    status, headers, body = server.call({ "PATH_INFO" => url, "REQUEST_METHOD" => "GET",
                                          "HTTP_SEC_FETCH_SITE" => "same-origin" })
    [status, headers, body.join]
  end

  it "serves the subtitles of the video's version at an address of the work screen" do
    video = opened("clip.mp4")
    expect(board.attach_subtitles(video["id"], sha256: video.dig("file", "sha256"), path: kept_subtitles)).to be(true)
    url = addresses.fetch(video["id"])
    expect(url).to start_with(Monadic::Workbench::AssetServer::PREFIX)
    status, headers, body = fetch(url)
    expect(status).to eq(200)
    expect(headers).to include("content-type" => "text/vtt; charset=utf-8", "cache-control" => "no-store")
    expect(body).to eq(vtt)
  end

  it "serves them only to a page of this server" do
    video = opened("clip.mp4")
    board.attach_subtitles(video["id"], sha256: video.dig("file", "sha256"), path: kept_subtitles)
    status, = server.call({ "PATH_INFO" => addresses.fetch(video["id"]), "REQUEST_METHOD" => "GET",
                            "HTTP_SEC_FETCH_SITE" => "cross-site" })
    expect(status).to eq(404)
  end

  it "gives no address for a video without them, an audio file, or another version of the video" do
    plain = opened("plain.mp4")
    expect(addresses).not_to have_key(plain["id"])

    audio = opened("talk.mp3", "ID3\x04\x00\x00\x00\x00\x00\x00 a talk".b)
    expect(board.attach_subtitles(audio["id"], sha256: audio.dig("file", "sha256"), path: kept_subtitles)).to be(false)
    expect(addresses).not_to have_key(audio["id"])

    video = opened("clip.mp4")
    expect(board.attach_subtitles(video["id"], sha256: "0" * 64, path: kept_subtitles)).to be(false)
    board.attach_subtitles(video["id"], sha256: video.dig("file", "sha256"), path: kept_subtitles)
    url = addresses.fetch(video["id"])
    File.binwrite(File.join(@data, "clip.mp4"), mp4 + "more")
    opened("clip.mp4", mp4 + "more")
    expect(addresses).not_to have_key(video["id"])
    expect(fetch(url).first).to eq(409)
  end

  it "serves nothing from outside the chat's own run folders" do
    video = opened("clip.mp4")
    sha = video.dig("file", "sha256")
    File.write(File.join(@data, "transcript.vtt"), vtt)
    other_chat = kept_subtitles(Monadic::Workspace::Ids.generate(:chat))
    mine = kept_subtitles
    ["transcript.vtt", other_chat, mine.sub("transcript.vtt", "../transcript.vtt"),
     mine.sub("transcript.vtt", "transcript.srt")].each do |path|
      board.attach_subtitles(video["id"], sha256: sha, path: path)
      expect(fetch(addresses.fetch(video["id"])).first).to eq(404), path
    end
  end

  it "serves nothing that is not WebVTT, and says when the file is gone" do
    video = opened("clip.mp4")
    sha = video.dig("file", "sha256")
    path = kept_subtitles(chat, "<html>not subtitles</html>")
    board.attach_subtitles(video["id"], sha256: sha, path: path)
    expect(fetch(addresses.fetch(video["id"])).first).to eq(404)
    File.delete(File.join(@data, path))
    expect(fetch(addresses.fetch(video["id"])).first).to eq(410)
  end
end
