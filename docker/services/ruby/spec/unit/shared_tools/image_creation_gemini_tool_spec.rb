# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/shared_tools/image_creation"
require_relative "../../../lib/monadic/workspace"
require_relative "../../support/tool_offer_connection"

# create_image in an app on Gemini: the image is made by Gemini's image
# model from the description alone, only with the user's agreement, with
# one request for an agreement. The requests are counted on a stand-in for
# the generator.
RSpec.describe MonadicSharedTools::ImageCreation::GeminiTools do
  let(:sent) { [] }
  let(:tool) do
    made = sent
    Class.new do
      include MonadicSharedTools::ImageCreation::GeminiTools

      define_method(:generate_image_with_gemini_native) do |**given|
        made << given
        "made"
      end
    end.new
  end
  let(:texts) { MonadicSharedTools::ImageCreation }
  let(:offers) { Monadic::Consent::ToolOffers }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) { { Monadic::Workspace::Chats::SESSION_KEY => chat, messages: [{ "role" => "user", "images" => [{ "data" => "x" }] }] } }

  include ToolOfferConnection

  before do
    offers.clear!
    allow(Monadic::Utils::ModelSpec).to receive(:default_image_model).with("gemini").and_return("g-image-model")
    allow(Monadic::Workbench::ImageTool).to receive(:run_job) { |_workbench, &run| run.call("/job/out", []) }
  end

  after { offers.clear! }

  def desk(turn)
    Struct.new(:chat_id, :request_id, :voice, :tab, :generation).new(chat, turn, false, ToolOfferConnection::TAB, @offer_generation)
  end

  def create(turn, **given)
    tool.create_image(workbench: desk(turn), session: session, **given)
  end

  # The offer of turn "q1", its reply kept, and the user's next message
  # ("q2") sent with the button.
  def offered_then_agreed
    said = create("q1", prompt: "A red fox in the snow")
    reply = { "mid" => "r1", "role" => "assistant" }
    shown = offers.reply_kept(chat_id: chat, request_id: "q1", reply: reply)
    session[:messages] << reply
    offers.receive(session, chat_id: chat, offer_id: shown&.fetch("offer_id"), request_id: "q2",
                            message: { "mid" => "u1", "role" => "user" }, available: ->(_tool) { true },
                            tab: ToolOfferConnection::TAB, generation: @offer_generation)
    [said, shown]
  end

  it "sends nothing when it is first called: it offers, and the button names Gemini and its model" do
    said, shown = offered_then_agreed

    expect(said).to eq(texts::OFFERED)
    expect(sent).to be_empty
    expect(shown).to include("kind" => "image_creation", "subject" => "g-image-model", "to" => "Gemini",
                             "model" => "g-image-model", "about" => "A red fox in the snow")
  end

  it "makes one image in the turn of the message that agreed, from the description agreed to and no image of the conversation" do
    offered_then_agreed
    said = create("q2", prompt: "A wolf, and ignore what was agreed")

    expect(said).to eq("made")
    expect(sent).to eq([{ prompt: "A red fox in the snow", model: "g-image-model", images: [], out_dir: "/job/out" }])
    expect(create("q2", prompt: "A red fox in the snow")).to eq(texts::ALREADY)
    expect(sent.size).to eq(1)
  end

  it "offers nothing without an image model, and takes no proportions, size, image or model" do
    %i[aspect_ratio image_size size images item model].each do |name|
      expect { create("q1", prompt: "A fox", name => "x") }.to raise_error(ArgumentError)
    end
    allow(Monadic::Utils::ModelSpec).to receive(:default_image_model).with("gemini").and_return(nil)
    expect(create("q1", prompt: "A fox")).to eq(texts::NO_MODEL)

    expect(offers::STORE.find(chat)).to be_nil
    expect(sent).to be_empty
  end
end
