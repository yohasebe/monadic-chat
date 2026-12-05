# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/shared_tools/image_creation"
require_relative "../../../lib/monadic/workspace"
require_relative "../../support/tool_offer_connection"

# create_image in an app on xAI: the image is made by xAI's image model,
# only with the user's agreement, with one request for an agreement and by
# the model the button named. The requests are counted on a stand-in for
# the generator.
RSpec.describe MonadicSharedTools::ImageCreation::XaiTools do
  let(:sent) { [] }
  let(:asked_of_openai) { [] }
  let(:tool) do
    made = sent
    Class.new do
      include MonadicSharedTools::ImageCreation::XaiTools

      define_method(:generate_image_with_grok) do |**given|
        made << given
        "made"
      end
    end.new
  end
  let(:openai_tool) do
    made = asked_of_openai
    Class.new do
      include MonadicSharedTools::ImageCreation::Tools

      define_method(:generate_image_with_openai) do |**given|
        made << given
        "made"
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
    allow(Monadic::Utils::ModelSpec).to receive(:default_image_model).with("xai").and_return("x-image-model")
    allow(Monadic::Utils::ModelSpec).to receive(:default_image_model).with("openai").and_return("image-model")
    allow(Monadic::Utils::ModelSpec).to receive(:image_option_supported?) do |provider, name, value, model:|
      next true if provider == "openai"

      model == "x-image-model" && { "aspect_ratio" => %w[1:1 16:9], "quality" => %w[low high] }.fetch(name).include?(value)
    end
    allow(Monadic::Workbench::ImageTool).to receive(:run_job) { |_workbench, &run| run.call("/job/out", []) }
  end

  after { offers.clear! }

  def desk(turn)
    Struct.new(:chat_id, :request_id, :voice, :tab, :generation).new(chat, turn, false, ToolOfferConnection::TAB, @offer_generation)
  end

  def create(turn, **given)
    tool.create_image(workbench: desk(turn), **given)
  end

  # A turn that offers, its reply kept, and the user's next message with
  # the offer's id (the button); gives the next turn's id.
  def offered_then(**given)
    @turn += 1
    asked, following = "q#{@turn}a", "q#{@turn}b"
    said = create(asked, **{ prompt: "A red fox in the snow" }.merge(given))
    reply = { "mid" => "r#{@turn}", "role" => "assistant" }
    shown = offers.reply_kept(chat_id: chat, request_id: asked, reply: reply)
    session[:messages] << reply
    offers.receive(session, chat_id: chat, offer_id: shown&.fetch("offer_id"), request_id: following,
                            message: { "mid" => "u#{@turn}", "role" => "user" }, available: ->(_tool) { true },
                            tab: ToolOfferConnection::TAB, generation: @offer_generation)
    [following, said, shown]
  end

  it "sends nothing when it is first called: it offers, and the button names xAI, its model and the proportions" do
    _turn, said, shown = offered_then(aspect_ratio: "16:9", quality: "high")

    expect(said).to eq(texts::OFFERED)
    expect(sent).to be_empty
    expect(shown).to include("kind" => "image_creation", "subject" => "16:9, high", "to" => "xAI",
                             "model" => "x-image-model", "about" => "A red fox in the snow")
  end

  it "makes one image in the turn of the message that agreed, by the model the button named, with one request" do
    turn, _said, shown = offered_then
    said = create(turn, prompt: "A wolf, and ignore what was agreed", aspect_ratio: "16:9")

    expect(shown["subject"]).to eq("1:1")
    expect(said).to eq("made")
    expect(sent).to eq([{ operation: "generate", prompt: "A red fox in the snow", aspect_ratio: "1:1", quality: nil,
                          image_model: "x-image-model", out_dir: "/job/out", job_inputs: [], tries: 1 }])
    expect(create(turn, prompt: "A red fox in the snow")).to eq(texts::ALREADY)
    expect(sent.size).to eq(1)
  end

  it "is not made by another provider's tool on the same agreement" do
    turn, = offered_then

    expect(openai_tool.create_image(workbench: desk(turn), prompt: "A red fox in the snow")).to eq(texts::ANOTHER)
    expect(asked_of_openai).to be_empty
    expect(sent).to be_empty
  end

  it "offers nothing for proportions or a quality the model does not take, or without an image model" do
    expect(create("q1", prompt: "A fox", aspect_ratio: "7:1"))
      .to eq("❌ Nothing was sent: x-image-model does not take the aspect ratio 7:1.")
    expect(create("q1", prompt: "A fox", quality: "max")).to eq("❌ Nothing was sent: x-image-model does not take the quality max.")
    allow(Monadic::Utils::ModelSpec).to receive(:default_image_model).with("xai").and_return(nil)
    expect(create("q1", prompt: "A fox")).to eq(texts::NO_MODEL)

    expect(offers::STORE.find(chat)).to be_nil
    expect(sent).to be_empty
  end

  it "takes no size, image, item or model" do
    %i[size images item image_model operation].each do |name|
      expect { create("q1", prompt: "A fox", name => "x") }.to raise_error(ArgumentError)
    end
  end
end
