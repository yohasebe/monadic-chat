# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/shared_tools/image_creation"
require_relative "../../../lib/monadic/workspace"

# create_image has the chat's provider make a new image from a description,
# in one request for a call. The requests are counted on a stand-in for
# the generator.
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
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:desk) { Struct.new(:chat_id, :request_id).new(chat, "q1") }

  before do
    allow(Monadic::Utils::ModelSpec).to receive(:default_image_model).with("openai").and_return("image-model")
    allow(Monadic::Workbench::ImageTool).to receive(:refusal).and_return(nil)
    allow(Monadic::Workbench::ImageTool).to receive(:run_job) { |_workbench, &run| run.call("/job/out", []) }
  end

  def create(**given)
    tool.create_image(workbench: desk, **given)
  end

  before do
    allow(Monadic::Utils::ModelSpec).to receive(:image_option_supported?) do |_provider, name, value, model:|
      model == "image-model" && { "size" => %w[1024x1024 1536x1024], "quality" => %w[low high] }.fetch(name).include?(value)
    end
  end

  it "makes one image with one request that is not sent again, of the default size without one" do
    expect(create(prompt: " A red fox in the snow ")).to eq("made")
    expect(sent).to eq([{ operation: "generate", model: "image-model", prompt: "A red fox in the snow", n: 1,
                          size: "1024x1024", quality: nil, output_format: "png", out_dir: "/job/out",
                          job_inputs: [], tries: 1 }])
  end

  it "makes it with the size and quality given" do
    create(prompt: "A fox", size: "1536x1024", quality: "high")
    expect(sent.first).to include(size: "1536x1024", quality: "high")
  end

  it "gives the generator's answer back when it made nothing, and sends nothing more" do
    answers << "❌ The image was not made."
    expect(create(prompt: "A fox")).to eq("❌ The image was not made.")
    expect(sent.size).to eq(1)
  end

  it "sends nothing for a description that is missing or too long, or an option the model does not take" do
    expect(create(prompt: " ")).to eq(texts::NO_PROMPT)
    expect(create).to eq(texts::NO_PROMPT)
    expect(create(prompt: "x" * (texts::PROMPT_CHARS + 1))).to eq(texts::TOO_LONG)
    expect(create(prompt: "A fox", size: "64x64")).to eq("❌ Nothing was sent: image-model does not take the size 64x64.")
    expect(create(prompt: "A fox", quality: "max")).to eq("❌ Nothing was sent: image-model does not take the quality max.")
    expect(sent).to be_empty
  end

  it "sends nothing where the work screen refuses the run" do
    allow(Monadic::Workbench::ImageTool).to receive(:refusal).and_return("❌ refused")
    expect(create(prompt: "A fox")).to eq("❌ refused")
    expect(sent).to be_empty
  end

  it "takes no image, item, file or model to start from" do
    %i[images item file_path model operation].each do |name|
      expect { create(prompt: "A fox", name => "x") }.to raise_error(ArgumentError)
    end
    expect(sent).to be_empty
  end
end
