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
# screen aloud into one audio file, only with the user's agreement: a call
# offers, the user's next message agrees, and the call of that message's
# turn sends the file's parts, each once, and keeps the audio only when
# every part was read. The requests are counted on a stand-in for the
# provider.
RSpec.describe MonadicSharedTools::SpeechFile::Tools do
  let(:tool) { Class.new { include MonadicSharedTools::SpeechFile::Tools }.new }
  let(:texts) { MonadicSharedTools::SpeechFile }
  let(:offers) { Monadic::Consent::ToolOffers }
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
    offers.clear!
    @turn = 0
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

  after { offers.clear! }

  def read_aloud(part, as: part)
    [200, { "choices" => [{ "finish_reason" => "stop", "message" => {
      "audio" => { "data" => Base64.strict_encode64("<#{part}>"), "transcript" => as }
    } }] }.to_json]
  end

  def desk(turn, spoken: false)
    Struct.new(:chat_id, :request_id, :voice, :tab, :generation).new(chat, turn, spoken, ToolOfferConnection::TAB, @offer_generation)
  end

  # The text file on the work screen, as MediaItem finds it.
  def put(name, bytes)
    path = File.join(@data, name)
    File.binwrite(path, bytes)
    allow(Monadic::Workbench::MediaItem).to receive(:found).with(anything, item, kinds: %w[text])
      .and_return({ kind: "text", name: name, sha256: Digest::SHA256.hexdigest(bytes), record: { path: path } })
  end

  # spoken: in a turn of a voice conversation.
  def make(turn, spoken: false, **given)
    tool.make_speech_file(item: item, session: session, workbench: desk(turn, spoken: spoken), **given)
  end

  # A turn that offers, its reply kept, and the user's next message, with
  # the offer's id (the button) or without; gives the next turn's id.
  def offered_then(agreed: true, **given)
    @turn += 1
    asked, following = "q#{@turn}a", "q#{@turn}b"
    said = make(asked, **given)
    reply = { "mid" => "r#{@turn}", "role" => "assistant" }
    shown = offers.reply_kept(chat_id: chat, request_id: asked, reply: reply)
    session[:messages] << reply
    offers.receive(session, chat_id: chat, offer_id: agreed ? shown&.fetch("offer_id") : nil, request_id: following,
                            message: { "mid" => "u#{@turn}", "role" => "user" }, available: ->(_tool) { true },
                            tab: ToolOfferConnection::TAB, generation: @offer_generation)
    session[:messages] << { "mid" => "u#{@turn}", "role" => "user" }
    [following, said, shown, reply]
  end

  def kept_files
    Dir.glob(File.join(@data, "**", "*.mp3"))
  end

  it "sends nothing when it is first called: it offers, and the button says what would go where, and how much" do
    _turn, said, shown = offered_then(agreed: false)

    expect(parts.size).to be > 2
    expect(said).to eq(texts::OFFERED)
    expect(sent).to be_empty
    expect(shown).to include("kind" => "speech_file", "subject" => "talk.md", "to" => "OpenAI", "model" => speech::MODEL,
                             "voice" => "coral", "characters" => talk.length.to_s, "requests" => parts.size.to_s)
  end

  it "sends each part once, in order, in the turn of the message that agreed, and keeps one file of them all" do
    turn, = offered_then(voice: "ash")
    said = make(turn, voice: "ash")

    expect(sent).to eq(parts.map { |part| { part: part, voice: "ash", format: "mp3" } })
    expect(kept_files.map { |path| File.basename(path) }).to eq(["talk.mp3"])
    expect(File.binread(kept_files.first)).to eq(parts.map { |part| "<#{part}>" }.join)
    expect(said).to include("talk.mp3").and include("read by OpenAI (#{speech::MODEL}) in the voice ash")
      .and include("in #{parts.size} requests")
  end

  it "sends at most its parts for an agreement, for calls made one after another or together" do
    turn, = offered_then
    said = Array.new(6) { Thread.new { make(turn) } }.map { |thread| thread.join(5)&.value }
    said << make(turn)

    expect(sent.size).to eq(parts.size)
    expect(said.compact.size).to eq(7)
    expect(kept_files.size).to eq(1)
  end

  it "does not send without the agreement: a message without the button, or a later turn" do
    turn, = offered_then(agreed: false)
    expect(make(turn)).to eq(texts::OFFERED)

    turn, = offered_then
    expect(make("#{turn}-later")).to eq(texts::OFFERED)
    expect(sent).to be_empty
  end

  it "stops at the first part that is not read as written: no part after it is sent, none is sent again, and no file is made" do
    turn, = offered_then
    answers << nil << read_aloud(parts[1], as: "Something else entirely was said here instead.")
    said = make(turn)

    expect(sent.map { |request| request[:part] }).to eq(parts.first(2))
    expect(said).to include("1 of #{parts.size} parts were read").and include("part 2 was not read (mismatch)")
      .and include("no file was made")
    expect(kept_files).to be_empty
    expect(make(turn)).to eq(texts::ALREADY)
    expect(sent.size).to eq(2)
  end

  it "does not say whether a part was read when no answer came back, and does not send it again" do
    turn, = offered_then
    answers << IOError.new("closed")
    said = make(turn)

    expect(sent.size).to eq(1)
    expect(said).to include("0 of #{parts.size} parts were read").and include("whether it was read is not known")
    expect(kept_files).to be_empty
  end

  it "says which key or service failed by a fixed word, and stops" do
    turn, = offered_then
    answers << [401, '{"error":{"message":"a provider text that is not repeated"}}']
    said = make(turn)

    expect(said).to include("part 1 was not read (unauthorized)")
    expect(said).not_to include("provider text")
    expect(sent.size).to eq(1)
  end

  it "sends no further part once the answer was stopped" do
    turn, = offered_then
    @while_sending = ->(count) { cancel_reply!(turn) if count == 2 }
    said = make(turn)

    expect(sent.size).to eq(2)
    expect(said).to include("2 of #{parts.size} parts were read").and include("Part 3 and the parts after it were not sent")
    expect(kept_files).to be_empty
  end

  it "sends no further part once another connection took the tab's place, and none at all when it did before" do
    turn, = offered_then
    @while_sending = ->(count) { reconnect! if count == 1 }
    make(turn)
    expect(sent.size).to eq(1)

    @while_sending = nil
    turn, = offered_then
    reconnect!
    expect(make(turn)).to eq(texts::ALREADY)
    expect(sent.size).to eq(1)
  end

  it "sends nothing for another version of the file, or another voice, than the one agreed to" do
    turn, = offered_then
    expect(make(turn, voice: "ash")).to eq(texts::ANOTHER)
    put("talk.md", "#{talk} And one more sentence was added afterwards.")
    expect(make(turn)).to eq(texts::ANOTHER)

    expect(sent).to be_empty
  end

  it "shows the file made earlier from the same text and voice again, without sending or offering" do
    turn, = offered_then
    make(turn)
    again = make("later")

    expect(sent.size).to eq(parts.size)
    expect(again).to include("talk.mp3").and include("nothing was sent again")
    expect(kept_files.size).to eq(1)
  end

  it "offers again, and sends nothing, when the file made earlier is gone or is not the audio that was kept" do
    turn, = offered_then
    make(turn)
    File.binwrite(kept_files.first, "other audio")
    expect(make("later")).to eq(texts::OFFERED)
    FileUtils.rm_f(kept_files)
    expect(make("still later")).to eq(texts::OFFERED)

    expect(sent.size).to eq(parts.size)
  end

  it "reads in the model's default voice without one, and in no other voice than one the model has" do
    _turn, _said, shown = offered_then(agreed: false)
    expect(shown["voice"]).to eq("coral")

    said = make("q9", voice: "Nobody")
    expect(said).to include('there is no voice "nobody"').and include("coral, ash")
    expect(offers::STORE.find(chat)&.request_id).not_to eq("q9")
    expect(sent).to be_empty
  end

  it "offers nothing for a text that is too long, has nothing to read, is not text, or is of another kind of file" do
    put("talk.md", "word " * (texts::CHARACTERS / 5 + 1))
    expect(make("q1")).to eq(texts::TOO_LONG)
    put("talk.md", " \n ... \n")
    expect(make("q1")).to eq(texts::EMPTY)
    put("talk.md", "caf\xE9 au lait".b)
    expect(make("q1")).to eq(texts::NOT_READ)
    put("talk.csv", talk)
    expect(make("q1")).to eq(texts::NOT_TEXT)

    expect(offers::STORE.find(chat)).to be_nil
    expect(sent).to be_empty
  end

  it "offers nothing for a text within the length taken that splits into more parts than one agreement covers" do
    sentence = "#{Array.new(60) { 'tide' }.join(' ')}."
    many = Array.new(texts::REQUESTS + 1) { sentence }.join(" ")
    put("talk.md", many)

    expect(many.length).to be <= texts::CHARACTERS
    expect(Monadic::Utils::SpeechParts.split(many).size).to eq(texts::REQUESTS + 1)
    expect(make("q1")).to eq(texts::TOO_LONG)
    expect(offers::STORE.find(chat)).to be_nil
    expect(sent).to be_empty

    put("talk.md", Array.new(texts::REQUESTS) { sentence }.join(" "))
    expect(make("q2")).to eq(texts::OFFERED)
    expect(sent).to be_empty
  end

  it "offers nothing when the file is not the version on the work screen" do
    put("talk.md", talk)
    File.binwrite(File.join(@data, "talk.md"), "Another text was written to the file.")

    expect(make("q1")).to eq(texts::NOT_READ)
    expect(offers::STORE.find(chat)).to be_nil
  end

  it "does not offer in a voice chat or without an OpenAI key, and does not send once the key is gone" do
    expect(make("v1", spoken: true)).to eq(texts::IN_VOICE)
    turn, = offered_then
    stub_const("CONFIG", { "OPENAI_API_KEY" => " " })
    expect(make(turn)).to eq(texts::NO_KEY)
    expect(make("q1")).to eq(texts::NO_KEY)

    expect(sent).to be_empty
  end

  it "sends nothing for an item that is refused, or no item" do
    allow(Monadic::Workbench::MediaItem).to receive(:found)
      .and_raise(Monadic::Workbench::MediaItem::Refused, Monadic::Workbench::MediaItem::NOT_ON_SCREEN)
    expect(make("q1")).to eq("❌ The speech file was not made: #{Monadic::Workbench::MediaItem::NOT_ON_SCREEN}")
    expect(tool.make_speech_file(item: " ", workbench: desk("q1"))).to eq(texts::NO_ITEM)
    expect(offers::STORE.find(chat)).to be_nil
  end

  it "takes no text, no path and no way of speaking" do
    expect { make("q1", text: "Read this.") }.to raise_error(ArgumentError)
    expect { make("q1", file_path: "other-chat/talk.md") }.to raise_error(ArgumentError)
    expect { make("q1", instructions: "Whisper.") }.to raise_error(ArgumentError)
    expect(sent).to be_empty
  end
end
