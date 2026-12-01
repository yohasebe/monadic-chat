# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require "stringio"
require "securerandom"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/channel"

# The × of an item the user uploaded from their computer in this turn, and
# had not sent, moves the uploaded copy to the chat's trash; nothing else is
# ever moved.
RSpec.describe Monadic::Workbench::UploadCopy do
  around do |example|
    Dir.mktmpdir("workbench-upload-copy-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      @data = File.realpath(@data)
      example.run
    end
  end

  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) { { chat_id: chat, _ws_generation: 1, parameters: { "app_name" => "ChatOpenAI" } } }
  let(:live) { ->(tab) { { "tab-1" => 1 }[tab] } }
  let(:board) { Monadic::Workbench::Board.for(chat) }
  let(:epoch) { Monadic::Workspace::Chats.epoch(chat) }
  let(:origin) { { actor: :user, source: :panel, tab: "tab-1", generation: 1 } }
  let(:logged) { [] }

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = live
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::Workbench::Channel).to receive(:changed)
    allow(Monadic::Utils::ExtraLogger).to receive(:enabled?).and_return(true)
    allow(Monadic::Utils::ExtraLogger).to receive(:log) { |message = nil, &block| logged << (block ? block.call : message).to_s }
  end

  after { Monadic::Workspace::Ledger.clear_unsettled! }

  # The user uploads name (as /attachments does) and it is put on the
  # work screen (as the page then asks): the item and the file.
  def upload(name = "notes.txt", bytes = "uploaded #{SecureRandom.hex(4)}\n")
    record = Monadic::Workspace::Attachments.accept!(chat_id: chat, app_name: "ChatOpenAI", purpose: "workbench",
                                                     original_name: name, source: StringIO.new(bytes))
    answer = Monadic::Workbench::Channel.open_attachment({ "attachment_id" => record[:attachment_id], "request" => 1 },
                                                         session, tab: "tab-1", generation: 1, live: live)
    item = board.item(answer["item_id"])
    [item, File.join(@data, item.dig("file", "path"))]
  end

  def remove(item)
    board.accept(item_id: item["id"], action: "remove", operation_id: "op-#{SecureRandom.hex(6)}", epoch: epoch,
                 sha256: board.item(item["id"]).dig("file", "sha256"))
  end

  # Where the copy at file is once moved to the chat's trash, or nil.
  def in_trash(file)
    Dir.glob(File.join(@data, "conversations", "*", "trash", "*-removed-upload", "inputs", File.basename(file))).first
  end

  def trashed_files = Dir.glob(File.join(@data, "conversations", "*", "trash", "**", "*")).select { |f| File.file?(f) }

  def end_turn!
    request = Monadic::Workspace::Ids.generate(:request)
    board.begin_reply(request)
    board.end_reply(request)
  end

  it "moves the copy the user uploaded in this turn to the chat's trash when its × takes it off, saying nothing of its name" do
    item, file = upload
    bytes = File.binread(file)
    expect(item["upload"]).to include("path" => item.dig("file", "path"))
    _, operation = remove(item)
    expect(operation["state"]).to eq("removed")
    expect(File.exist?(file)).to be(false)
    trashed = in_trash(file)
    expect(trashed).to start_with(File.join(File.dirname(File.dirname(file)), "trash/"))
    expect(File.binread(trashed)).to eq(bytes)
    expect(logged.join("\n")).not_to include(File.basename(file))
    expect(logged.join("\n")).not_to include(item.dig("file", "path"))
  end

  it "keeps a file of the shared folder opened from the Files tab" do
    folder = Monadic::Workspace::Folders.ensure_for_chat!(chat, app_name: "ChatOpenAI")[:relative_dir]
    path = File.join(folder, "inputs", "mine.txt")
    File.write(File.join(@data, path), "already there")
    item, = board.add_file(path: path, origin: origin, epoch: epoch, wait: 0)
    expect(item["upload"]).to be_nil
    remove(item)
    expect(File.exist?(File.join(@data, path))).to be(true)
  end

  it "keeps an upload that was sent (the × puts it away), and one the AI placed" do
    item, file = upload
    end_turn!
    _, operation = remove(item)
    expect(operation["state"]).to eq("stashed")
    expect(File.exist?(file)).to be(true)

    request = Monadic::Workspace::Ids.generate(:request)
    board.begin_reply(request)
    folder = Monadic::Workspace::Folders.ensure_for_chat!(chat, app_name: "ChatOpenAI")[:relative_dir]
    path = File.join(folder, "inputs", "by-ai.txt")
    File.write(File.join(@data, path), "made by a tool")
    placed, = board.add_file(path: path, origin: { actor: :agent, request_id: request }, epoch: epoch, wait: 0,
                                  upload: { "path" => path })
    board.end_reply(request)
    expect(placed["upload"]).to be_nil
    remove(placed)
    expect(File.exist?(File.join(@data, path))).to be(true)
  end

  it "keeps the copy when it was swapped for a link, changed, or replaced by another file" do
    outside = File.join(@data, "outside.txt")
    File.write(outside, "not the chat's")
    item, file = upload
    File.unlink(file)
    File.symlink(outside, file)
    remove(item)
    expect(File.symlink?(file)).to be(true)
    expect(File.exist?(outside)).to be(true)

    item, file = upload
    File.write(file, "edited after the upload", mode: "r+")
    remove(item)
    expect(File.exist?(file)).to be(true)

    item, file = upload
    bytes = File.binread(file)
    File.unlink(file)
    File.binwrite(file, bytes)
    remove(item)
    expect(File.exist?(file)).to be(true)
    expect(logged.grep(/kept/).size).to eq(3)
    expect(trashed_files).to be_empty
  end

  it "keeps the copy another item names, and deletes nothing for a mark it was not given" do
    item, file = upload
    data = board.instance_variable_get(:@data)
    twin = data["items"][item["id"]].merge("id" => "i_#{SecureRandom.hex(10)}")
    data["items"][twin["id"]] = twin
    remove(item)
    expect(File.exist?(file)).to be(true)

    # A record edited to mark a file the upload did not make.
    folder = Monadic::Workspace::Folders.ensure_for_chat!(chat, app_name: "ChatOpenAI")[:relative_dir]
    path = File.join(folder, "inputs", "earlier.txt")
    File.write(File.join(@data, path), "an earlier file")
    other, = board.add_file(path: path, origin: origin, epoch: epoch, wait: 0)
    uploaded, = upload
    board.instance_variable_get(:@data)["items"][other["id"]]["upload"] = uploaded["upload"].merge("path" => path)
    remove(board.item(other["id"]))
    expect(File.exist?(File.join(@data, path))).to be(true)
    expect(trashed_files).to be_empty
  end

  it "keeps an earlier file of the same name: the upload makes a new one" do
    folder = Monadic::Workspace::Folders.ensure_for_chat!(chat, app_name: "ChatOpenAI")[:relative_dir]
    earlier = File.join(@data, folder, "inputs", "notes.txt")
    File.write(earlier, "the earlier one")
    item, file = upload("notes.txt")
    expect(file).not_to eq(earlier)
    remove(item)
    expect(File.exist?(file)).to be(false)
    expect(in_trash(file)).not_to be_nil
    expect(File.read(earlier)).to eq("the earlier one")
    expect(in_trash(earlier)).to be_nil
  end

  it "decides a race with the send by the board's lock: a send first keeps it, a × first leaves it out of the turn" do
    item, file = upload
    request = Monadic::Workspace::Ids.generate(:request)
    board.begin_reply(request)
    expect { remove(item) }.to raise_error(Monadic::Workbench::Board::Refused)
    board.end_reply(request)
    remove(item)
    expect(File.exist?(file)).to be(true)

    item, file = upload
    remove(item)
    expect(File.exist?(file)).to be(false)
    expect(in_trash(file)).not_to be_nil
    request = Monadic::Workspace::Ids.generate(:request)
    board.begin_reply(request)
    expect(board.snapshot[:items].map { |i| i[:id] }).not_to include(item["id"])
    board.end_reply(request)
  end
end
