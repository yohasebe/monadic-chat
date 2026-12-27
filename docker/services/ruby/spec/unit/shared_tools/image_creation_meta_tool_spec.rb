# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/shared_tools/image_creation"
require_relative "../../../lib/monadic/workspace"

# create_image and edit_image in an app on Meta: one request to Meta's
# default image model, with no image but the item named.
RSpec.describe MonadicSharedTools::ImageCreation::MetaTools do
  let(:sent) { [] }
  let(:tool) do
    made = sent
    Class.new do
      include MonadicSharedTools::ImageCreation::MetaTools

      define_method(:generate_image_with_meta) { |**given| (made << given) && "made" }
    end.new
  end
  let(:desk) { Struct.new(:chat_id, :request_id).new(Monadic::Workspace::Ids.generate(:chat), "q1") }
  let(:image_tool) { Monadic::Workbench::ImageTool }

  before do
    allow(image_tool).to receive(:refusal).and_return(nil)
    allow(image_tool).to receive(:run_job) { |_workbench, **_, &run| run.call("/job/out", ["/job/in/input.png"]) }
  end

  it "makes one image from the description, sending no image" do
    expect(tool.create_image(prompt: " A fox ", workbench: desk)).to eq("made")
    expect(sent).to eq([{ operation: "generate", prompt: "A fox", size: "1024x1024", out_dir: "/job/out" }])
  end

  it "changes the item named, and sends nothing without one" do
    source = image_tool::Source.new(board_input: { content_type: "image/png", bytes: "PNG" })
    allow(image_tool).to receive(:item_source).with(desk, "i_1").and_return(source)

    expect(tool.edit_image(item: "i_1", prompt: "Make it night", workbench: desk)).to eq("made")
    expect(sent).to eq([{ operation: "edit", prompt: "Make it night", size: nil, out_dir: "/job/out",
                          job_inputs: ["/job/in/input.png"] }])
    expect(tool.edit_image(prompt: "Make it night", workbench: desk)).to eq(MonadicSharedTools::ImageCreation::NO_ITEM)
    expect(sent.size).to eq(1)
  end

  it "gives the further images named after the one to edit, and refuses more than the provider takes" do
    source = image_tool::Source.new(board_input: { content_type: "image/png", bytes: "PNG" })
    other = Monadic::Workbench::BoardEdit::Input.new(role: "original", bytes: "B", content_type: "image/png")
    allow(image_tool).to receive(:item_source).with(desk, "i_1").and_return(source)
    allow(image_tool).to receive(:item_image).and_return({ content_type: "image/png", bytes: "B" })

    tool.edit_image(item: "i_1", prompt: "Put the hat on the fox", more_items: ["i_2"], workbench: desk)
    expect(image_tool).to have_received(:run_job).with(desk, board_input: source.board_input, drawn: nil, others: [other])

    most = MonadicSharedTools::ImageCreation::MOST_IMAGES.fetch("meta")
    expect(tool.edit_image(item: "i_1", prompt: "Combine", more_items: (2..(most + 1)).map { |n| "i_#{n}" }, workbench: desk))
      .to eq("❌ At most #{most} images go with one edit: nothing is edited.")
    expect(sent.size).to eq(1)
  end

  it "sends nothing for a size the model is not offered with" do
    expect(tool.create_image(prompt: "A fox", size: "9999x1", workbench: desk)).to start_with("❌ Nothing was sent:")
    expect(sent).to be_empty
  end
end
