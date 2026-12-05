# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require_relative "../../../lib/monadic/shared_tools/music_critique"
require_relative "../../../lib/monadic/workspace"
require_relative "../../support/tool_offer_connection"

# critique_music asks Gemini for a critique of a recording of the chat's work
# screen, only with the user's agreement: a call offers, the user's next
# message agrees, and the call of that message's turn sends, at most once
# for an agreement. The sends are counted on a stand-in for Gemini.
RSpec.describe MonadicSharedTools::MusicCritique::Tools do
  let(:tool) { Class.new { include MonadicSharedTools::MusicCritique::Tools }.new }
  let(:texts) { MonadicSharedTools::MusicCritique }
  let(:offers) { Monadic::Consent::ToolOffers }
  let(:result) { AudioAnalysisAgent::Result }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:item) { "i_#{'a' * 20}" }
  let(:sent) { [] }
  let(:answers) { [] }
  let(:session) { { Monadic::Workspace::Chats::SESSION_KEY => chat, messages: [] } }

  around do |example|
    Dir.mktmpdir("music-critique-spec") do |dir|
      @data = File.realpath(FileUtils.mkdir_p(File.join(dir, "data")).first)
      @state = File.join(dir, "state")
      example.run
    end
  end

  include ToolOfferConnection

  before do
    offers.clear!
    @turn = 0
    stub_const("CONFIG", { "GEMINI_API_KEY" => "test-key" })
    allow(Monadic::Utils::Environment).to receive_messages(data_path: @data, state_path: @state)
    allow(Monadic::Utils::ModelSpec).to receive(:default_audio_model).with("gemini").and_return("gemini-audio")
    put("take.mp3", "a" * 64)
    # As the agent does: nothing goes unless before_send says so.
    allow(AudioAnalysisAgent).to receive(:request) do |audio_path:, prompt:, model:, sha256:, before_send:|
      next result.new(:not_sent, "The request was not agreed to") unless before_send.call

      sent << { path: audio_path, prompt: prompt, model: model, sha256: sha256 }
      answers.shift || result.new(:done, "A lively, slightly rushed performance.")
    end
  end

  after { offers.clear! }

  def desk(turn, voice: false)
    Struct.new(:chat_id, :request_id, :voice, :tab, :generation).new(chat, turn, voice, ToolOfferConnection::TAB, @offer_generation)
  end

  # The item the user put on the work screen, as MediaItem finds it.
  def put(name, sha256, kind: "audio")
    allow(Monadic::Workbench::MediaItem).to receive(:found)
      .with(anything, item, kinds: %w[audio midi], placed_by_user: true)
      .and_return({ kind: kind, name: name, sha256: sha256, record: { path: "/kept/#{name}", relative_path: "a/#{name}" } })
  end

  def critique(turn, voice: false, **given)
    tool.critique_music(item: item, workbench: desk(turn, voice: voice), **given)
  end

  # A turn that offers, its reply kept, and the user's next message, with
  # the offer's id (the button) or without; gives the next turn's id.
  def offered_then(agreed: true, **given)
    @turn += 1
    asked, following = "q#{@turn}a", "q#{@turn}b"
    said = critique(asked, **given)
    reply = { "mid" => "r#{@turn}", "role" => "assistant" }
    shown = offers.reply_kept(chat_id: chat, request_id: asked, reply: reply)
    session[:messages] << reply
    offers.receive(session, chat_id: chat, offer_id: agreed ? shown&.fetch("offer_id") : nil, request_id: following,
                            message: { "mid" => "u#{@turn}", "role" => "user" }, available: ->(_tool) { true },
                            tab: ToolOfferConnection::TAB, generation: @offer_generation)
    session[:messages] << { "mid" => "u#{@turn}", "role" => "user" }
    [following, said, shown, reply]
  end

  it "sends nothing when it is first called: it offers, and the button says what would go where" do
    _turn, said, shown, reply = offered_then(agreed: false, focus: "  the piano\n solo ")

    expect(said).to eq(texts::OFFERED)
    expect(sent).to be_empty
    expect(shown).to include("kind" => "music_critique", "subject" => "take.mp3", "to" => "Gemini",
                             "model" => "gemini-audio", "about" => "the piano solo")
    expect(reply["tool_offer"]["state"]).to eq("declined")
  end

  it "sends the recording once in the turn of the message that agreed, and says who made the critique" do
    turn, = offered_then
    said = critique(turn)

    expect(sent).to match([{ path: "/kept/take.mp3", prompt: a_string_matching(/interpretive, qualitative critique/i),
                             model: "gemini-audio", sha256: "a" * 64 }])
    expect(said).to start_with("A lively, slightly rushed performance.")
    expect(said).to include("made by Gemini (gemini-audio) from the recording take.mp3")
    expect(said).not_to include(texts::NOT_KEPT)
  end

  it "sends once for an agreement, for calls made one after another or together" do
    turn, = offered_then
    said = Array.new(6) { Thread.new { critique(turn) } }.map { |thread| thread.join(5)&.value }
    said << critique(turn)

    expect(sent.size).to eq(1)
    expect(said.count { |text| text.to_s.start_with?("A lively") }).to be >= 1
    expect(said.compact.size).to eq(7)
  end

  it "does not send without the agreement: a message without the button, a later turn, or a reply's own turn" do
    turn, = offered_then(agreed: false)
    expect(critique(turn)).to eq(texts::OFFERED)

    turn, = offered_then
    expect(critique("#{turn}-later")).to eq(texts::OFFERED)
    expect(sent).to be_empty
  end

  it "does not send for another recording, focus or model than the one agreed to" do
    turn, = offered_then
    expect(critique(turn, focus: "intonation")).to eq(texts::ANOTHER)
    put("take.mp3", "b" * 64)
    expect(critique(turn)).to eq(texts::ANOTHER)
    put("take.mp3", "a" * 64)
    allow(Monadic::Utils::ModelSpec).to receive(:default_audio_model).with("gemini").and_return("gemini-other")
    expect(critique(turn)).to eq(texts::ANOTHER)

    expect(sent).to be_empty
  end

  it "does not send for another item than the one agreed to, even one with the same audio" do
    turn, = offered_then
    allow(Monadic::Workbench::MediaItem).to receive(:found)
      .with(anything, "i_#{'b' * 20}", kinds: %w[audio midi], placed_by_user: true)
      .and_return({ kind: "audio", name: "copy.mp3", sha256: "a" * 64, record: { path: "/kept/copy.mp3" } })

    expect(tool.critique_music(item: "i_#{'b' * 20}", workbench: desk(turn))).to eq(texts::ANOTHER)
    expect(sent).to be_empty
    expect(critique(turn)).to start_with("A lively")
  end

  it "does not send again on the same agreement after the answer was lost, refused or empty" do
    {
      result.new(:unknown, "Gemini request failed") => texts::LOST,
      result.new(:refused, "Gemini API error (400): bad audio") => "❌ The critique was not made: Gemini API error (400): bad audio",
      result.new(:empty, "Gemini answered without an analysis") => "❌ The critique was not made: Gemini answered without an analysis"
    }.each do |answer, told|
      sent.clear
      answers << answer
      turn, = offered_then

      expect(critique(turn)).to eq(told)
      expect(critique(turn)).to eq(texts::ALREADY)
      expect(sent.size).to eq(1)
    end
  end

  it "asks again only on a new agreement" do
    answers << result.new(:unknown, "Gemini request failed")
    turn, = offered_then
    critique(turn)
    turn, = offered_then

    expect(critique(turn)).to start_with("A lively")
    expect(sent.size).to eq(2)
  end

  it "gives the critique made earlier for the same recording and focus without sending or offering" do
    turn, = offered_then
    critique(turn)
    again = critique("later")

    expect(sent.size).to eq(1)
    expect(again).to start_with("A lively, slightly rushed performance.").and include("nothing was sent again")
    expect(offers::STORE.find(chat)&.state).to eq(:used)
  end

  it "ends an agreement to a critique that is already kept, without sending" do
    turn, = offered_then
    critique(turn)
    offers.clear!
    allow(Monadic::Workbench::RunRecord).to receive(:find).and_return(nil, { record: { "critique" => "Kept." } })
    turn, = offered_then

    expect(critique(turn)).to start_with("Kept.")
    expect(offers.accepted(chat, turn)).to be_nil
    expect(sent.size).to eq(1)
  end

  it "gives the critique it got even when it could not be kept, and says so" do
    allow(Monadic::Workbench::RunRecord).to receive(:write).and_return(false)
    turn, = offered_then
    said = critique(turn)

    expect(said).to start_with("A lively").and include(texts::NOT_KEPT)
    expect(critique(turn)).to eq(texts::ALREADY)
    expect(sent.size).to eq(1)
  end

  it "does not offer in a voice chat or without a Gemini key" do
    expect(critique("v1", voice: true)).to eq(texts::IN_VOICE)
    stub_const("CONFIG", {})
    expect(critique("q1")).to eq(texts::NO_KEY)

    expect(offers::STORE.find(chat)).to be_nil
    expect(sent).to be_empty
  end

  it "does not send once the key is gone after the agreement" do
    turn, = offered_then
    stub_const("CONFIG", { "GEMINI_API_KEY" => " " })

    expect(critique(turn)).to eq(texts::NO_KEY)
    expect(sent).to be_empty
  end

  it "sends nothing for a MIDI file, an item that is refused, or no item" do
    put("piece.mid", "c" * 64, kind: "midi")
    expect(critique("q1")).to eq(texts::NOT_AUDIO)

    allow(Monadic::Workbench::MediaItem).to receive(:found)
      .and_raise(Monadic::Workbench::MediaItem::Refused, Monadic::Workbench::MediaItem::NOT_PLACED_BY_USER)
    expect(critique("q1")).to eq("❌ The critique was not made: #{Monadic::Workbench::MediaItem::NOT_PLACED_BY_USER}")
    expect(tool.critique_music(item: " ", workbench: desk("q1"))).to eq(texts::NO_ITEM)
    expect(sent).to be_empty
    expect(offers::STORE.find(chat)).to be_nil
  end

  it "takes no path and no attachment id" do
    expect { critique("q1", file_path: "other-chat/take.mp3") }.to raise_error(ArgumentError)
    expect { critique("q1", attachment_id: "x") }.to raise_error(ArgumentError)
    expect(sent).to be_empty
  end

  it "cuts a long focus, the same in what the button shows and what is sent" do
    turn, _said, shown = offered_then(focus: "x" * 1000)
    critique(turn, focus: "x" * 1000)

    expect(shown["about"]).to eq("x" * 300)
    expect(sent.first[:prompt]).to include("user: #{'x' * 300}\n").and(satisfy { |prompt| !prompt.include?("x" * 301) })
  end
end
