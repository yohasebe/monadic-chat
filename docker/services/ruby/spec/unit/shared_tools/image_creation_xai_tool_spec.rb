# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/shared_tools/image_creation"
require_relative "../../../lib/monadic/workspace"

# create_image in an app on xAI: the image is made by xAI's image model,
# the provider's default one only, in one request for a call. The requests
# are counted on a stand-in for the generator.
RSpec.describe MonadicSharedTools::ImageCreation::XaiTools do
  let(:sent) { [] }
  let(:answers) { [] }
  let(:tool) do
    made = sent
    said = answers
    Class.new do
      include MonadicSharedTools::ImageCreation::XaiTools

      define_method(:generate_image_with_grok) do |**given|
        made << given
        said.shift || "made"
      end
    end.new
  end
  let(:texts) { MonadicSharedTools::ImageCreation }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:desk) { Struct.new(:chat_id, :request_id).new(chat, "q1") }

  before do
    allow(Monadic::Utils::ModelSpec).to receive(:default_image_model).with("xai").and_return("x-image-model")
    allow(Monadic::Workbench::ImageTool).to receive(:refusal).and_return(nil)
    allow(Monadic::Workbench::ImageTool).to receive(:run_job) { |_workbench, &run| run.call("/job/out", []) }
  end

  def create(**given)
    tool.create_image(workbench: desk, **given)
  end

  before do
    allow(Monadic::Utils::ModelSpec).to receive(:image_option_supported?) do |provider, name, value, model:|
      provider == "xai" && model == "x-image-model" &&
        { "aspect_ratio" => %w[1:1 16:9], "quality" => %w[low high] }.fetch(name).include?(value)
    end
  end

  it "makes one image with one request that names the model and is not sent again, square without proportions" do
    expect(create(prompt: "A red fox in the snow")).to eq("made")
    expect(sent).to eq([{ operation: "generate", prompt: "A red fox in the snow", aspect_ratio: "1:1", quality: nil,
                          image_model: "x-image-model", out_dir: "/job/out", job_inputs: [], tries: 1 }])
  end

  it "makes it with the proportions and quality given, and sends nothing for ones the model does not take" do
    create(prompt: "A fox", aspect_ratio: "16:9", quality: "high")
    expect(sent.first).to include(aspect_ratio: "16:9", quality: "high")

    expect(create(prompt: "A fox", aspect_ratio: "7:3")).to eq("❌ Nothing was sent: x-image-model does not take the aspect ratio 7:3.")
    expect(sent.size).to eq(1)
  end

  it "sends nothing without an image model, and takes no size, image or model" do
    %i[size images item image_model model].each do |name|
      expect { create(prompt: "A fox", name => "x") }.to raise_error(ArgumentError)
    end
    allow(Monadic::Utils::ModelSpec).to receive(:default_image_model).with("xai").and_return(nil)
    expect(create(prompt: "A fox")).to eq(texts::NO_MODEL)
    expect(sent).to be_empty
  end
end
