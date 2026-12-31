# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require_relative "../../../apps/auto_forge/auto_forge_tools"

RSpec.describe AutoForge::PageCheck do
  let(:root) { Dir.mktmpdir }
  let(:owner) { MonadicSharedTools::BrowserOwner }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:folder) { File.join(Monadic::Workspace::Folders.ensure_for_chat!(chat, app_name: "AutoForge")[:relative_dir], "auto_forge", "Timer") }
  let(:path) { File.join(folder, "index.html") }
  let(:asked) { [] }
  let(:events) { [] }
  let(:started) { { success: true, session_id: "own" } }
  let(:check) { described_class.new.tap { |own| allow(own).to receive(:check_selenium_or_error).and_return(nil) } }

  before do
    data = FileUtils.mkdir_p(File.join(root, "data")).first
    allow(Monadic::Utils::Environment).to receive_messages(data_path: data, shared_volume: data, in_container?: true,
                                                           state_path: FileUtils.mkdir_p(File.join(root, "state")).first)
    allow(Monadic::Workspace::Ledger).to receive(:default).and_return(Monadic::Workspace::Ledger.new(File.join(root, "state", "ledger.db")))
    allow(owner).to receive(:navigator) { |args, **| asked << args; JSON.generate(started) }
    allow(owner).to receive(:with_job) { |&block| block.call(->(id) { events << [:named, id] }) }
    allow(owner).to receive(:close_quietly) { |id| events << [:closed, id] }
    allow(Monadic::WorkScreen::AppCheck).to receive(:run) do |session, html, steps:|
      events << [:checked, session, html, *steps]
      { loaded: true, errors: [], picture: "PNG" }
    end
    FileUtils.mkdir_p(File.join(data, folder))
    File.write(File.join(data, path), "<p>timer</p>")
  end

  after { FileUtils.remove_entry(root) }

  def pictures = Dir.glob(File.join(root, "data", folder, "*.png"))

  it "checks the page in a session of its own without a network, named to its slot and closed" do
    result = check.call(path, chat: chat)
    expect(asked).to eq([["--action", "start", "--managed", "--sealed"]])
    expect(events).to eq([[:named, "own"], [:checked, "own", "<p>timer</p>"], [:closed, "own"]])
    expect(result).to eq(loaded: true, errors: [], screenshot: pictures.first.delete_prefix("#{root}/data/"))
    expect(File.binread(pictures.first)).to eq("PNG")
  end

  it "passes the steps on" do
    check.call(path, chat: chat, steps: [:step])
    expect(events[1]).to eq([:checked, "own", "<p>timer</p>", :step])
  end

  it "writes a picture over no other, and tells what it found then too" do
    allow(Time).to receive(:now).and_return(Time.at(0))
    check.call(path, chat: chat)
    File.binwrite(pictures.first, "earlier")
    expect(check.call(path, chat: chat)).to eq(loaded: true, errors: ["The picture of the page could not be saved. That is no fault of the page."])
    expect(pictures.map { |file| File.binread(file) }).to eq(["earlier"])
  end

  it "closes the session when the check does not run" do
    allow(Monadic::WorkScreen::AppCheck).to receive(:run).and_raise(Monadic::WorkScreen::AppCheck::Unavailable, "no")
    expect { check.call(path, chat: chat) }.to raise_error(described_class::Unavailable, "no")
    expect(events).to eq([[:named, "own"], [:closed, "own"]])
  end

  it "says why there is no browser" do
    started.replace(success: false, error: "No browser is free right now")
    expect { check.call(path, chat: chat) }.to raise_error(described_class::Unavailable, /No browser is free/)
    allow(owner).to receive(:with_job).and_raise(owner::Full)
    expect { check.call(path, chat: chat) }.to raise_error(described_class::Unavailable)
    expect(events).to eq([])
  end

  it "opens only a page of the chat's own projects, and starts no browser for another" do
    other = Monadic::Workspace::Ids.generate(:chat)
    Monadic::Workspace::Folders.ensure_for_chat!(other, app_name: "AutoForge")
    File.symlink("/etc/hosts", File.join(root, "data", FileUtils.mkdir_p(File.join(root, "data", File.dirname(folder), "Link")).first.delete_prefix("#{root}/data/"), "index.html"))
    [[path, other], [File.join(File.dirname(folder), "Link", "index.html"), chat], [File.join(folder, "other.html"), chat],
     ["/etc/hosts", chat], ["../#{path}", chat], [nil, chat]].each do |wrong, whose|
      expect { check.call(wrong, chat: whose) }.to raise_error(described_class::Unavailable), wrong.to_s
    end
    File.binwrite(File.join(root, "data", path), "x" * (Monadic::WorkScreen::SealedPage::HTML_LIMIT + 1))
    expect { check.call(path, chat: chat) }.to raise_error(described_class::Unavailable, /too large/)
    expect(asked).to eq([])
  end
end
