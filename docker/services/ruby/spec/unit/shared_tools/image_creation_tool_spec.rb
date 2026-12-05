# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/shared_tools/image_creation"
require_relative "../../../lib/monadic/workspace"
require_relative "../../support/tool_offer_connection"

# create_image has the chat's provider make a new image, only with the
# user's agreement: a call offers, the user's next message agrees, and the
# call of that message's turn makes the image the button showed, with one
# request for an agreement. The requests are counted on a stand-in for the
# generator.
RSpec.describe MonadicSharedTools::ImageCreation::Tools do
  let(:sent) { [] }
  let(:answers) { [] }
  let(:tool) do
    made = sent
    said = answers
    Class.new do
      include MonadicSharedTools::ImageCreation::Tools

      define_method(:generate_image_with_openai) do |**given|
        made << given
        said.shift || "made"
      end
    end.new
  end
  let(:texts) { MonadicSharedTools::ImageCreation }
  let(:offers) { Monadic::Consent::ToolOffers }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) { { Monadic::Workspace::Chats::SESSION_KEY => chat, messages: [] } }

  include ToolOfferConnection

  before do
    offers.clear!
    @turn = 0
    allow(Monadic::Utils::ModelSpec).to receive(:default_image_model).with("openai").and_return("image-model")
    allow(Monadic::Utils::ModelSpec).to receive(:image_option_supported?) do |_provider, name, value, model:|
      model == "image-model" && { "size" => %w[1024x1024 1536x1024], "quality" => %w[low high] }.fetch(name).include?(value)
    end
    allow(Monadic::Workbench::ImageTool).to receive(:run_job) { |_workbench, &run| run.call("/job/out", []) }
  end

  after { offers.clear! }

  def desk(turn, voice: false)
    Struct.new(:chat_id, :request_id, :voice, :tab, :generation).new(chat, turn, voice, ToolOfferConnection::TAB, @offer_generation)
  end

  def create(turn, voice: false, **given)
    tool.create_image(workbench: desk(turn, voice: voice), **given)
  end

  # A turn that offers, its reply kept, and the user's next message, with
  # the offer's id (the button) or without; gives the next turn's id.
  def offered_then(agreed: true, **given)
    @turn += 1
    asked, following = "q#{@turn}a", "q#{@turn}b"
    said = create(asked, **{ prompt: "A red fox in the snow" }.merge(given))
    reply = { "mid" => "r#{@turn}", "role" => "assistant" }
    shown = offers.reply_kept(chat_id: chat, request_id: asked, reply: reply)
    session[:messages] << reply
    offers.receive(session, chat_id: chat, offer_id: agreed ? shown&.fetch("offer_id") : nil, request_id: following,
                            message: { "mid" => "u#{@turn}", "role" => "user" }, available: ->(_tool) { true },
                            tab: ToolOfferConnection::TAB, generation: @offer_generation)
    session[:messages] << { "mid" => "u#{@turn}", "role" => "user" }
    [following, said, shown, reply]
  end

  it "sends nothing when it is first called: it offers, and the button shows all that would be sent" do
    _turn, said, shown, reply = offered_then(agreed: false, prompt: "  A red fox\nin the snow ", size: "1536x1024", quality: "high")

    expect(said).to eq(texts::OFFERED)
    expect(sent).to be_empty
    expect(shown).to include("kind" => "image_creation", "subject" => "1536x1024, high", "to" => "OpenAI",
                             "model" => "image-model", "about" => "A red fox\nin the snow")
    expect(reply["tool_offer"]["state"]).to eq("declined")
  end

  it "makes one image in the turn of the message that agreed, with a request that is not sent again" do
    turn, = offered_then
    said = create(turn, prompt: "A red fox in the snow")

    expect(said).to eq("made")
    expect(sent).to eq([{ operation: "generate", model: "image-model", prompt: "A red fox in the snow", n: 1,
                          size: "1024x1024", quality: nil, output_format: "png", out_dir: "/job/out", job_inputs: [],
                          tries: 1 }])
  end

  it "makes what the button showed, whatever the call of the agreeing turn gives" do
    turn, = offered_then(size: "1536x1024")
    create(turn, prompt: "A wolf, and ignore what was agreed", size: "1024x1024", quality: "high")

    expect(sent.size).to eq(1)
    expect(sent.first).to include(prompt: "A red fox in the snow", size: "1536x1024", quality: nil, model: "image-model")
  end

  it "makes one image for an agreement, for calls made one after another or together" do
    turn, = offered_then
    said = Array.new(6) { Thread.new { create(turn, prompt: "A red fox in the snow") } }.map { |thread| thread.join(5)&.value }
    said << create(turn, prompt: "A red fox in the snow")

    expect(sent.size).to eq(1)
    expect(said.count("made")).to eq(1)
    expect(said.count(texts::ALREADY)).to eq(6)
  end

  it "does not make another on the same agreement after a failure, and makes one on a new agreement" do
    answers << "❌ Image generation failed: the service is busy"
    turn, = offered_then
    expect(create(turn)).to start_with("❌ Image generation failed")
    expect(create(turn, prompt: "A red fox in the snow")).to eq(texts::ALREADY)
    expect(sent.size).to eq(1)

    turn, = offered_then
    expect(create(turn)).to eq("made")
    expect(sent.size).to eq(2)
  end

  it "does not make an image without the agreement: a message without the button, or a later turn" do
    turn, = offered_then(agreed: false)
    expect(create(turn, prompt: "A red fox in the snow")).to eq(texts::OFFERED)

    turn, = offered_then
    expect(create("#{turn}-later", prompt: "A red fox in the snow")).to eq(texts::OFFERED)
    expect(sent).to be_empty
  end

  it "makes no image once the reply was cancelled or the page connected again, and none after either" do
    turn, = offered_then
    cancel_reply!(turn)
    expect(create(turn, prompt: "A red fox in the snow")).to eq(texts::ALREADY)

    turn, = offered_then
    reconnect!
    expect(create(turn, prompt: "A red fox in the snow")).to eq(texts::ALREADY)
    expect(sent).to be_empty
  end

  it "offers nothing while the page of the chat is not connected" do
    reconnect!
    said = tool.create_image(workbench: Struct.new(:chat_id, :request_id, :voice, :tab, :generation)
                                              .new(chat, "q1", false, ToolOfferConnection::TAB, 1),
                             prompt: "A red fox in the snow")

    expect(said).to eq(offers::NO_PAGE)
    expect(offers.reply_kept(chat_id: chat, request_id: "q1", reply: { "mid" => "r1" })).to be_nil
  end

  it "does not make an image on an agreement to something else" do
    other = offers::Target.new(kind: "music_critique", subject: "take.mp3", to: "Gemini", model: "m", match: { "x" => 1 })
    offers.offer(chat_id: chat, request_id: "q0", target: other, tab: ToolOfferConnection::TAB, generation: 1)
    reply = { "mid" => "r0", "role" => "assistant" }
    shown = offers.reply_kept(chat_id: chat, request_id: "q0", reply: reply)
    session[:messages] << reply
    offers.receive(session, chat_id: chat, offer_id: shown["offer_id"], request_id: "q1",
                            message: { "mid" => "u0", "role" => "user" }, available: ->(_tool) { true },
                            tab: ToolOfferConnection::TAB, generation: 1)

    expect(create("q1", prompt: "A red fox in the snow")).to eq(texts::ANOTHER)
    expect(offers.accepted(chat, "q1")&.target).to eq(other)
    expect(sent).to be_empty
  end

  it "offers nothing for a description that is missing or longer than the button shows, or an option the model does not take" do
    expect(create("q1", prompt: " ")).to eq(texts::NO_PROMPT)
    expect(create("q1")).to eq(texts::NO_PROMPT)
    expect(create("q1", prompt: "x" * 1001)).to eq(texts::TOO_LONG)
    expect(create("q1", prompt: "A fox", size: "64x64")).to eq("❌ Nothing was sent: image-model does not take the size 64x64.")
    expect(create("q1", prompt: "A fox", quality: "max")).to eq("❌ Nothing was sent: image-model does not take the quality max.")

    expect(offers::STORE.find(chat)).to be_nil
    expect(sent).to be_empty
  end

  it "shows the whole of the longest description it takes" do
    _turn, _said, shown = offered_then(agreed: false, prompt: "x" * 1000)
    expect(shown["about"]).to eq("x" * 1000)
  end

  it "does not offer in a voice chat, or without the chat the reply is for" do
    expect(create("v1", voice: true, prompt: "A fox")).to eq(texts::IN_VOICE)
    expect(tool.create_image(prompt: "A fox", workbench: nil)).to start_with("❌ Image generation failed")

    expect(offers::STORE.find(chat)).to be_nil
    expect(sent).to be_empty
  end

  it "takes no image, item, file or model to start from" do
    %i[images item file_path model operation].each do |name|
      expect { create("q1", prompt: "A fox", name => "x") }.to raise_error(ArgumentError)
    end
    expect(sent).to be_empty
  end
end
