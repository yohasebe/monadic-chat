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
    allow(Monadic::Utils::ModelSpec).to receive(:get_provider_models).with("gemini", "image").and_return(%w[g-image-model g-other])
    allow(Monadic::Workbench::ImageTool).to receive(:refusal).and_return(nil)
    allow(Monadic::Workbench::ImageTool).to receive(:run_job) { |_workbench, &run| run.call("/job/out", []) }
  end

  def create(**given)
    tool.create_image(workbench: desk, **given)
  end

  it "makes one image from the description and no image of the conversation" do
    session = { messages: [{ "role" => "user", "images" => [{ "data" => "x" }] }] }
    expect(tool.create_image(prompt: "A red fox in the snow", session: session, workbench: desk)).to eq("made")
    expect(sent).to eq([{ prompt: "A red fox in the snow", model: "g-image-model", images: [], out_dir: "/job/out",
                          aspect_ratio: "", image_size: "" }])
  end

  it "makes it with the model, proportions and resolution given, and sends nothing for ones it does not take" do
    create(prompt: "A fox", model: "g-other", aspect_ratio: "16:9", image_size: "2K")
    expect(sent.first).to include(model: "g-other", aspect_ratio: "16:9", image_size: "2K")

    expect(create(prompt: "A fox", model: "other")).to eq("❌ Nothing was sent: the image model is one of g-image-model, g-other.")
    expect(create(prompt: "A fox", aspect_ratio: "wide")).to eq(texts::BAD_RATIO)
    expect(create(prompt: "A fox", image_size: "8K")).to eq(texts::BAD_SIZE)
    expect(sent.size).to eq(1)
  end

  it "sends nothing without an image model, and takes no size in pixels or image" do
    %i[size images item more_items].each do |name|
      expect { create(prompt: "A fox", name => "x") }.to raise_error(ArgumentError)
    end
    allow(Monadic::Utils::ModelSpec).to receive(:default_image_model).with("gemini").and_return(nil)
    expect(create(prompt: "A fox")).to eq(texts::NO_MODEL)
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

    it "makes one new image from the item's image alone, sent with the description" do
      allow(Monadic::Workbench::ImageTool).to receive(:job_input).with("/job/in/input.png")
                                                                  .and_return({ content_type: "image/png", bytes: "PNG" })
      expect(change(item: " i_1 ", prompt: " Make it night ")).to eq("made")
      expect(handed).to eq([{ board_input: source.board_input, drawn: nil, others: nil }])
      expect(sent).to eq([{ prompt: "Make it night", model: "g-image-model",
                            images: [{ "data" => "data:image/png;base64,#{Base64.strict_encode64('PNG')}" }],
                            out_dir: "/job/out", aspect_ratio: "", image_size: "" }])
      expect(tool.method(:edit_image).parameters.map(&:last)).to match_array(
        %i[item prompt more_items model aspect_ratio image_size session workbench]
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
      allow(Monadic::Workbench::ImageTool).to receive(:job_input).and_return({ content_type: "image/png", bytes: "PNG" })
      change(item: "i_1", prompt: "Put the hat on the fox", more_items: ["i_2", " ", "i_1", "i_2"])
      expect(handed).to eq([{ board_input: source.board_input, drawn: nil, others: [other] }])

      most = texts::MOST_IMAGES.fetch("gemini")
      expect(change(item: "i_1", prompt: "Combine", more_items: (2..(most + 1)).map { |n| "i_#{n}" }))
        .to eq("❌ At most #{most} images go with one edit: nothing is edited.")
      expect(sent.size).to eq(1)
    end

    it "says what the drawing on a whiteboard is before the user's words" do
      allow(Monadic::Workbench::ImageTool).to receive(:job_input).and_return({ content_type: "image/png", bytes: "A" })
      drawn = [Struct.new(:role, :bytes, :content_type).new("original", "A", "image/png")]
      allow(Monadic::Workbench::ImageTool).to receive(:item_source)
        .and_return(Monadic::Workbench::ImageTool::Source.new(inputs: drawn))
      change(item: "i_1", prompt: "Remove the circled sign")
      expect(sent.first[:prompt]).to eq(Monadic::Workbench::ImageTool::DRAWN_NOTE + "Remove the circled sign")
      expect(handed).to eq([{ board_input: nil, drawn: drawn, others: nil }])
    end
  end
end
