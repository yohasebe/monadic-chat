# frozen_string_literal: true

require_relative "../../spec_helper"
require 'json'
require_relative "../../../lib/monadic/adapters/media_generation_helper"

# The media generators run as an argv: each setting is one --name=value
# argument, the prompt goes on stdin, and the command is not logged.
RSpec.describe "MonadicHelper media generation commands" do
  let(:helper_class) do
    Class.new do
      include MonadicHelper

      attr_reader :last_command, :last_stdin, :last_log

      def send_command(command:, container:, stdin: nil, log: true, **_)
        @last_command = command
        @last_stdin = stdin
        @last_log = log
        '{"success": true}'
      end
    end
  end
  let(:helper) { helper_class.new }

  def prompt_sent
    JSON.parse(helper.last_stdin)["prompt"]
  end

  describe "#generate_image_with_grok" do
    it "sends the prompt on stdin, never as an argument, and logs nothing" do
      helper.generate_image_with_grok(prompt: 'a "blue" sky with $money', operation: "generate", out_dir: "/job")
      expect(helper.last_command.first(2)).to eq(["image_generator_grok.rb", "--text-from-stdin"])
      expect(prompt_sent).to eq('a "blue" sky with $money')
      expect(helper.last_command.join("\n")).not_to include("blue")
      expect(helper.last_log).to be(false)
    end

    it "passes each setting as one --name=value argument" do
      helper.generate_image_with_grok(prompt: "test", aspect_ratio: "16:9", quality: "high", operation: "edit",
                                      image_model: "grok-imagine-image-2.0", images: ["/data/my image (1).png"], out_dir: "/job")
      expect(helper.last_command).to include("--aspect-ratio=16:9", "--quality=high", "--operation=edit",
                                             "--model=grok-imagine-image-2.0", "--image=/data/my image (1).png", "--out-dir=/job")
    end

    it "omits the model when none is chosen so the script uses the provider default" do
      helper.generate_image_with_grok(prompt: "test", operation: "generate", out_dir: "/job")
      expect(helper.last_command.grep(/\A--model=/)).to be_empty
      helper.generate_image_with_grok(prompt: "test", operation: "generate", image_model: "  ", out_dir: "/job")
      expect(helper.last_command.grep(/\A--model=/)).to be_empty
    end
  end

  describe "#generate_image_with_openai" do
    it "sends the prompt on stdin and each setting as one argument" do
      helper.generate_image_with_openai(operation: "edit", model: "gpt-image-2.5-flare", prompt: 'a "test" prompt', n: 2,
                                        images: ["file with spaces.png"], out_dir: "/state/a b", job_inputs: ["/job/in/x.png"])
      expect(helper.last_command.first(2)).to eq(["image_generator_openai.rb", "--text-from-stdin"])
      expect(prompt_sent).to eq('a "test" prompt')
      expect(helper.last_command).to include("--operation=edit", "--model=gpt-image-2.5-flare", "--count=2",
                                             "--image=file with spaces.png", "--out-dir=/state/a b", "--job-input=/job/in/x.png")
      expect(helper.last_log).to be(false)
    end

    it "tells the generator how many requests it may send only when the caller says" do
      helper.generate_image_with_openai(operation: "generate", model: "m", prompt: "test", out_dir: "/job")
      expect(helper.last_command.grep(/\A--tries=/)).to be_empty
      helper.generate_image_with_openai(operation: "generate", model: "m", prompt: "test", out_dir: "/job", tries: 1)
      expect(helper.last_command).to include("--tries=1")
    end

    it "makes nothing without a job folder" do
      result = JSON.parse(helper.generate_image_with_openai(operation: "generate", model: "m", prompt: "test"))
      expect(result).to include("success" => false)
      expect(helper.last_command).to be_nil
      expect(JSON.parse(helper.generate_image_with_grok(prompt: "test"))).to include("success" => false)
      expect(helper.last_command).to be_nil
    end
  end

  describe "#generate_video_with_grok_imagine" do
    before do
      allow(Monadic::Workbench::ChatOutput).to receive(:run_folder)
        .and_return({ path: "/data/conversations/c/artifacts/j_1", relative: "conversations/c/artifacts/j_1" })
      allow(Monadic::Workbench::ChatOutput).to receive(:take).and_return(nil)
      allow(Monadic::Workbench::ChatOutput).to receive(:drop_if_empty)
    end

    it "makes nothing without a run folder" do
      allow(Monadic::Workbench::ChatOutput).to receive(:run_folder).and_return(nil)
      expect(JSON.parse(helper.generate_video_with_grok_imagine(prompt: "test"))).to include("success" => false)
      expect(helper.last_command).to be_nil
    end

    it "sends the prompt on stdin and the settings as arguments" do
      helper.generate_video_with_grok_imagine(prompt: 'a "cinematic" scene', duration: 5, aspect_ratio: "9:16")
      expect(helper.last_command.first(2)).to eq(["video_generator_grok.rb", "--text-from-stdin"])
      expect(prompt_sent).to eq('a "cinematic" scene')
      expect(helper.last_command).to include("--duration=5", "--aspect-ratio=9:16", "--max-wait=420",
                                             "--out-dir=/data/conversations/c/artifacts/j_1")
      expect(helper.last_log).to be(false)
    end
  end
end
