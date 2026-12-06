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

  describe "edit_image" do
    let(:source) { Monadic::Workbench::ImageTool::Source.new(board_input: { content_type: "image/png", bytes: "PNG" }) }

    before do
      allow(Monadic::Workbench::ImageTool).to receive(:item_source).with(desk, "i_1", nil).and_return(source)
      allow(Monadic::Workbench::ImageTool).to receive(:run_job) do |_workbench, board_input:, drawn:, &run|
        handed << { board_input: board_input, drawn: drawn }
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
      expect(handed).to eq([{ board_input: source.board_input, drawn: nil }])
      expect(sent).to eq([{ prompt: "Make it night", model: "g-image-model",
                            images: [{ "data" => "data:image/png;base64,#{Base64.strict_encode64('PNG')}" }],
                            out_dir: "/job/out" }])
      expect(tool.method(:edit_image).parameters.map(&:last)).to match_array(%i[item prompt session workbench])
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

    it "says what the drawing on a whiteboard is before the user's words" do
      allow(Monadic::Workbench::ImageTool).to receive(:job_input).and_return({ content_type: "image/png", bytes: "A" })
      drawn = [Struct.new(:role, :bytes, :content_type).new("original", "A", "image/png")]
      allow(Monadic::Workbench::ImageTool).to receive(:item_source)
        .and_return(Monadic::Workbench::ImageTool::Source.new(inputs: drawn))
      change(item: "i_1", prompt: "Remove the circled sign")
      expect(sent.first[:prompt]).to eq(Monadic::Workbench::ImageTool::DRAWN_NOTE + "Remove the circled sign")
      expect(handed).to eq([{ board_input: nil, drawn: drawn }])
    end
  end
end
