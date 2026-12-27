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
    allow(Monadic::Utils::ModelSpec).to receive(:get_provider_models).with("openai", "image").and_return(%w[image-model image-model-2])
    allow(Monadic::Workbench::ImageTool).to receive(:refusal).and_return(nil)
    allow(Monadic::Workbench::ImageTool).to receive(:run_job) { |_workbench, &run| run.call("/job/out", []) }
  end

  def create(**given)
    tool.create_image(workbench: desk, **given)
  end

  before do
    allow(Monadic::Utils::ModelSpec).to receive(:image_option_supported?) do |_provider, name, value, model:|
      model.start_with?("image-model") && { "size" => %w[auto 1024x1024 1536x1024], "quality" => %w[low high],
                                  "background" => %w[transparent opaque], "output_format" => %w[png jpeg webp] }.fetch(name).include?(value)
    end
  end

  it "makes one image with one request that is not sent again, of the default size without one" do
    expect(create(prompt: " A red fox in the snow ")).to eq("made")
    expect(sent).to eq([{ operation: "generate", model: "image-model", prompt: "A red fox in the snow", n: 1,
                          size: "1024x1024", quality: nil, output_format: "png", background: nil,
                          output_compression: nil, out_dir: "/job/out",
                          job_inputs: [], tries: 1 }])
  end

  it "makes it with the size and quality given" do
    create(prompt: "A fox", size: "1536x1024", quality: "high")
    expect(sent.first).to include(size: "1536x1024", quality: "high")
  end

  it "makes it with the model, format and background given" do
    create(prompt: "A fox", model: "image-model-2", output_format: "webp", background: "transparent", output_compression: 80)
    expect(sent.first).to include(model: "image-model-2", output_format: "webp", background: "transparent", output_compression: 80)
  end

  it "leaves out a compression given for a png" do
    [{ output_compression: 100 }, { output_compression: 0, output_format: "png" }].each do |given|
      expect(create(prompt: "A fox", **given)).to eq("made"), given.inspect
      expect(sent.last).to include(output_format: "png", output_compression: nil)
    end
  end

  it "sends nothing for a model not offered, or a format that does not go with the background or compression" do
    expect(create(prompt: "A fox", model: "other")).to eq("❌ Nothing was sent: the image model is one of image-model, image-model-2.")
    expect(create(prompt: "A fox", background: "transparent", output_format: "jpeg")).to eq(texts::NO_ALPHA)
    [{ output_compression: 0, output_format: "jpeg" },
     { output_compression: 101, output_format: "webp" }, { output_compression: "x", output_format: "webp" }].each do |given|
      expect(create(prompt: "A fox", **given)).to eq(texts::NO_COMPRESSION), given.inspect
    end
    expect(sent).to be_empty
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

  it "takes no image, item or file to start from" do
    %i[images item more_items file_path operation].each do |name|
      expect { create(prompt: "A fox", name => "x") }.to raise_error(ArgumentError)
    end
    expect(sent).to be_empty
  end

  describe "edit_image" do
    let(:source) { Monadic::Workbench::ImageTool::Source.new(board_input: { content_type: "image/png", bytes: "PNG" }) }

    before do
      allow(Monadic::Workbench::ImageTool).to receive(:item_source).with(desk, "i_1").and_return(source)
      allow(Monadic::Workbench::ImageTool).to receive(:run_job) do |_workbench, board_input:, drawn:, others:, &run|
        handed << { board_input: board_input, drawn: drawn, others: others }
        run.call("/job/out", ["/job/in/input.png"])
      end
    end

    let(:handed) { [] }

    def change(**given)
      tool.edit_image(workbench: desk, **given)
    end

    it "makes one new image from the item's image alone, in one request that is not sent again" do
      expect(change(item: " i_1 ", prompt: " Make it night ")).to eq("made")
      expect(handed).to eq([{ board_input: source.board_input, drawn: nil, others: nil }])
      expect(sent).to eq([{ operation: "edit", model: "image-model", prompt: "Make it night", n: 1, size: "auto",
                            quality: nil, output_format: "png", background: nil, output_compression: nil,
                            out_dir: "/job/out",
                            job_inputs: ["/job/in/input.png"], tries: 1 }])
    end

    it "takes the size and quality given, and no image or file" do
      change(item: "i_1", prompt: "Make it night", size: "1536x1024", quality: "high")
      expect(sent.first).to include(size: "1536x1024", quality: "high")
      expect(tool.method(:edit_image).parameters.map(&:last)).to match_array(
        %i[item prompt more_items model size quality background output_format output_compression session workbench]
      )
    end

    it "sends nothing without an item, without what to change, or where the work screen refuses the run" do
      expect(change(prompt: "Make it night")).to eq(texts::NO_ITEM)
      expect(change(item: " ", prompt: "Make it night")).to eq(texts::NO_ITEM)
      expect(change(item: "i_1")).to eq(texts::NO_PROMPT)
      allow(Monadic::Workbench::ImageTool).to receive(:refusal).and_return("❌ refused")
      expect(change(item: "i_1", prompt: "Make it night")).to eq("❌ refused")
      expect(sent).to be_empty
      expect(handed).to be_empty
    end

    it "sends nothing for an item that is not an image to edit, and edits nothing in its place" do
      allow(Monadic::Workbench::ImageTool).to receive(:item_source)
        .and_raise(Monadic::Workbench::ImageTool::NoSource, "❌ That item is not on the work screen now: nothing is edited.")
      expect(change(item: "conversations/a/b.png", prompt: "Make it night"))
        .to eq("❌ That item is not on the work screen now: nothing is edited.")
      expect(sent).to be_empty
      expect(handed).to be_empty
    end

    it "gives the further images named after the one to edit, each once, and refuses more than the provider takes" do
      other = Monadic::Workbench::BoardEdit::Input.new(role: "original", bytes: "B", content_type: "image/png")
      allow(Monadic::Workbench::ImageTool).to receive(:item_image).and_return({ content_type: "image/png", bytes: "B" })
      change(item: "i_1", prompt: "Put the hat on the fox", more_items: ["i_2", " ", "i_1", "i_2"])
      expect(handed).to eq([{ board_input: source.board_input, drawn: nil, others: [other] }])

      most = texts::MOST_IMAGES.fetch("openai")
      expect(change(item: "i_1", prompt: "Combine", more_items: (2..(most + 1)).map { |n| "i_#{n}" }))
        .to eq("❌ At most #{most} images go with one edit: nothing is edited.")
      expect(sent.size).to eq(1)
    end

    it "says what the drawing on a whiteboard is before the user's words" do
      drawn = [Struct.new(:role, :bytes, :content_type).new("original", "A", "image/png")]
      allow(Monadic::Workbench::ImageTool).to receive(:item_source)
        .and_return(Monadic::Workbench::ImageTool::Source.new(inputs: drawn))
      change(item: "i_1", prompt: "Remove the circled sign")
      expect(sent.first[:prompt]).to eq(Monadic::Workbench::ImageTool::DRAWN_NOTE + "Remove the circled sign")
      expect(handed).to eq([{ board_input: nil, drawn: drawn, others: nil }])
    end
  end
end
