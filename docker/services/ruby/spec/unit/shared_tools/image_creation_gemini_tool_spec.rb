# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/shared_tools/image_creation"
require_relative "../../../lib/monadic/workspace"

# create_image in an app on Gemini: the image is made by Gemini's image
# model from the description alone, in one request for a call. The
# requests are counted on a stand-in for the generator.
RSpec.describe MonadicSharedTools::ImageCreation::GeminiTools do
  let(:sent) { [] }
  let(:answers) { [] }
  let(:tool) do
    made = sent
    said = answers
    Class.new do
      include MonadicSharedTools::ImageCreation::GeminiTools

      define_method(:generate_image_with_gemini_native) do |**given|
        made << given
        said.shift || "made"
      end
    end.new
  end
  let(:texts) { MonadicSharedTools::ImageCreation }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:desk) { Struct.new(:chat_id, :request_id).new(chat, "q1") }

  before do
    allow(Monadic::Utils::ModelSpec).to receive(:default_image_model).with("gemini").and_return("g-image-model")
    allow(Monadic::Workbench::ImageTool).to receive(:refusal).and_return(nil)
    allow(Monadic::Workbench::ImageTool).to receive(:run_job) { |_workbench, &run| run.call("/job/out", []) }
  end

  def create(**given)
    tool.create_image(workbench: desk, **given)
  end

  it "makes one image from the description and no image of the conversation" do
    session = { messages: [{ "role" => "user", "images" => [{ "data" => "x" }] }] }
    expect(tool.create_image(prompt: "A red fox in the snow", session: session, workbench: desk)).to eq("made")
    expect(sent).to eq([{ prompt: "A red fox in the snow", model: "g-image-model", images: [], out_dir: "/job/out" }])
  end

  it "sends nothing without an image model, and takes no proportions, size, image or model" do
    %i[aspect_ratio image_size size images item model].each do |name|
      expect { create(prompt: "A fox", name => "x") }.to raise_error(ArgumentError)
    end
    allow(Monadic::Utils::ModelSpec).to receive(:default_image_model).with("gemini").and_return(nil)
    expect(create(prompt: "A fox")).to eq(texts::NO_MODEL)
    expect(sent).to be_empty
  end
end
