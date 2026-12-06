# frozen_string_literal: true

require "spec_helper"
require "base64"
require "digest"
require "json"
require "tmpdir"
require "fileutils"
require_relative "../../../lib/monadic/shared_tools/speech_file"
require_relative "../../../lib/monadic/workspace"
require_relative "../../support/tool_offer_connection"

# make_speech_file has the chat's provider read a text file of the work
# screen aloud into one audio file: a call sends the file's parts, each
# once, while its reply runs, and keeps the audio only when every part was
# read. The requests are counted on a stand-in for the provider.
RSpec.describe MonadicSharedTools::SpeechFile::Tools do
  let(:tool) { Class.new { include MonadicSharedTools::SpeechFile::Tools }.new }
  let(:texts) { MonadicSharedTools::SpeechFile }
  let(:speech) { Monadic::Utils::OpenAIAudioSpeech }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:item) { "i_#{'a' * 20}" }
  let(:sent) { [] }
  let(:answers) { [] }
  let(:session) { { Monadic::Workspace::Chats::SESSION_KEY => chat, messages: [] } }
  let(:talk) { Array.new(12) { |n| "This is sentence number #{n} of a talk about the tides, and it is long enough to matter." }.join(" ") }
  let(:parts) { Monadic::Utils::SpeechParts.split(talk) }

  around do |example|
    Dir.mktmpdir("speech-file-spec") do |dir|
      @data = File.realpath(FileUtils.mkdir_p(File.join(dir, "data")).first)
      @state = File.join(dir, "state")
      example.run
    end
  end

  include ToolOfferConnection

  before do
    stub_const("CONFIG", { "OPENAI_API_KEY" => "test-key" })
    allow(Monadic::Utils::Environment).to receive_messages(data_path: @data, state_path: @state)
    allow(Monadic::Utils::ModelSpec).to receive(:get_model_property).with(speech::MODEL, "tts_voices").and_return(%w[coral ash])
    allow(Monadic::Utils::ModelSpec).to receive(:get_model_property).with(speech::MODEL, "tts_default_voice").and_return("coral")
    allow(Monadic::Workbench::ChatOutput).to receive(:show).and_return(true)
    put("talk.md", talk)
    # The provider: reads each part as written, unless an answer is waiting.
    allow(speech).to receive(:post_with).with("test-key").and_return(lambda do |body|
      part = body.dig("messages", 1, "content").delete_prefix("#{speech::LABEL}\n")
      sent << { part: part, voice: body.dig("audio", "voice"), format: body.dig("audio", "format") }
      @while_sending&.call(sent.size)
      answer = answers.shift
      raise answer if answer.is_a?(Exception)

      answer || read_aloud(part)
    end)
  end

  def read_aloud(part, as: part)
    [200, { "choices" => [{ "finish_reason" => "stop", "message" => {
      "audio" => { "data" => Base64.strict_encode64("<#{part}>"), "transcript" => as }
    } }] }.to_json]
  end

  def desk(turn)
    Struct.new(:chat_id, :request_id, :tab, :generation).new(chat, turn, ToolOfferConnection::TAB, @offer_generation)
  end

  # The text file on the work screen, as MediaItem finds it.
  def put(name, bytes)
    path = File.join(@data, name)
    File.binwrite(path, bytes)
    allow(Monadic::Workbench::MediaItem).to receive(:found).with(anything, item, kinds: %w[text])
      .and_return({ kind: "text", name: name, sha256: Digest::SHA256.hexdigest(bytes), record: { path: path } })
  end

  def make(turn, **given)
    tool.make_speech_file(item: item, session: session, workbench: desk(turn), **given)
  end

  def kept_files
    Dir.glob(File.join(@data, "**", "*.mp3"))
  end

  it "sends each part once, in order, and keeps one file of them all" do
    said = make("q1", voice: "ash")

    expect(sent).to eq(parts.map { |part| { part: part, voice: "ash", format: "mp3" } })
    expect(kept_files.map { |path| File.basename(path) }).to eq(["talk.mp3"])
    expect(File.binread(kept_files.first)).to eq(parts.map { |part| "<#{part}>" }.join)
    expect(said).to include("talk.mp3").and include("read by OpenAI (#{speech::MODEL}) in the voice ash")
      .and include("in #{parts.size} requests")
  end

  it "stops at the first part that is not read as written: no part after it is sent, none is sent again, and no file is made" do
    answers << nil << read_aloud(parts[1], as: "Something else entirely was said here instead.")
    said = make("q1")

    expect(sent.map { |request| request[:part] }).to eq(parts.first(2))
    expect(said).to include("1 of #{parts.size} parts were read").and include("part 2 was not read (mismatch)")
      .and include("no file was made")
    expect(kept_files).to be_empty
  end

  it "does not say whether a part was read when no answer came back, and does not send it again" do
    answers << IOError.new("closed")
    said = make("q1")

    expect(sent.size).to eq(1)
    expect(said).to include("0 of #{parts.size} parts were read").and include("whether it was read is not known")
    expect(kept_files).to be_empty
  end

  it "says which key or service failed by a fixed word, and stops" do
    answers << [401, '{"error":{"message":"a provider text that is not repeated"}}']
    said = make("q1")

    expect(said).to include("part 1 was not read (unauthorized)")
    expect(said).not_to include("provider text")
    expect(sent.size).to eq(1)
  end

  it "sends no further part once the answer was stopped, and none for an answer that is not running" do
    @while_sending = ->(count) { cancel_reply!("q1") if count == 2 }
    said = make("q1")

    expect(sent.size).to eq(2)
    expect(said).to include("2 of #{parts.size} parts were read").and include("Part 3 and the parts after it were not sent")
    expect(kept_files).to be_empty

    cancel_reply!("q2")
    expect(make("q2")).to include("0 of #{parts.size} parts were read")
    expect(sent.size).to eq(2)
  end

  it "sends no further part once another connection took the tab's place, and none at all when it did before" do
    @while_sending = ->(count) { reconnect! if count == 1 }
    make("q1")
    expect(sent.size).to eq(1)

    @while_sending = nil
    stale = desk("q2")
    offer_reply("q2")
    reconnect!
    tool.make_speech_file(item: item, session: session, workbench: stale)
    expect(sent.size).to eq(1)
  end

  it "shows the file made earlier from the same text and voice again, without sending" do
    make("q1")
    again = make("later")

    expect(sent.size).to eq(parts.size)
    expect(again).to include("talk.mp3").and include("nothing was sent again")
    expect(kept_files.size).to eq(1)
  end

  it "reads the text again when the file made earlier is not the audio that was kept" do
    make("q1")
    File.binwrite(kept_files.first, "other audio")
    make("later")

    expect(sent.size).to eq(parts.size * 2)
  end

  it "reads in the model's default voice without one, and in no other voice than one the model has" do
    said = make("q9", voice: "Nobody")
    expect(said).to include('there is no voice "nobody"').and include("coral, ash")
    expect(sent).to be_empty

    make("q1")
    expect(sent.map { |request| request[:voice] }.uniq).to eq(["coral"])
  end

  it "sends nothing for a text that is too long, has nothing to read, is not text, or is of another kind of file" do
    put("talk.md", "word " * (texts::CHARACTERS / 5 + 1))
    expect(make("q1")).to eq(texts::TOO_LONG)
    put("talk.md", " \n ... \n")
    expect(make("q1")).to eq(texts::EMPTY)
    put("talk.md", "caf\xE9 au lait".b)
    expect(make("q1")).to eq(texts::NOT_READ)
    put("talk.csv", talk)
    expect(make("q1")).to eq(texts::NOT_TEXT)

    expect(sent).to be_empty
  end

  it "sends nothing for a text within the length taken that splits into more parts than one file takes" do
    sentence = "#{Array.new(60) { 'tide' }.join(' ')}."
    many = Array.new(texts::REQUESTS + 1) { sentence }.join(" ")
    put("talk.md", many)

    expect(many.length).to be <= texts::CHARACTERS
    expect(Monadic::Utils::SpeechParts.split(many).size).to eq(texts::REQUESTS + 1)
    expect(make("q1")).to eq(texts::TOO_LONG)
    expect(sent).to be_empty

    put("talk.md", Array.new(texts::REQUESTS) { sentence }.join(" "))
    make("q2")
    expect(sent.size).to eq(texts::REQUESTS)
  end

  it "sends nothing when the file is not the version on the work screen" do
    put("talk.md", talk)
    File.binwrite(File.join(@data, "talk.md"), "Another text was written to the file.")

    expect(make("q1")).to eq(texts::NOT_READ)
    expect(sent).to be_empty
  end

  it "sends nothing without an OpenAI key" do
    stub_const("CONFIG", { "OPENAI_API_KEY" => " " })
    expect(make("q1")).to eq(texts::NO_KEY)
    expect(sent).to be_empty
  end

  it "sends nothing for an item that is refused, or no item" do
    allow(Monadic::Workbench::MediaItem).to receive(:found)
      .and_raise(Monadic::Workbench::MediaItem::Refused, Monadic::Workbench::MediaItem::NOT_ON_SCREEN)
    expect(make("q1")).to eq("❌ The speech file was not made: #{Monadic::Workbench::MediaItem::NOT_ON_SCREEN}")
    expect(tool.make_speech_file(item: " ", workbench: desk("q1"))).to eq(texts::NO_ITEM)
    expect(sent).to be_empty
  end

  it "takes no text, no path and no way of speaking" do
    expect { make("q1", text: "Read this.") }.to raise_error(ArgumentError)
    expect { make("q1", file_path: "other-chat/talk.md") }.to raise_error(ArgumentError)
    expect { make("q1", instructions: "Whisper.") }.to raise_error(ArgumentError)
    expect(sent).to be_empty
  end
end
