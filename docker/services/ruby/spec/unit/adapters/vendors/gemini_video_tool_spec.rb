# frozen_string_literal: true

require "spec_helper"

# generate_video_with_gemini runs the bundled generator and returns its JSON;
# generate_video_with_veo takes the settings Veo had.
RSpec.describe "Gemini video tool", :no_api do
  let(:host) { Class.new(MonadicApp) { include GeminiHelper }.new }
  let(:session) { {} }
  let(:commands) { [] }

  # The video goes in a run folder of the chat.
  let(:job) { { path: "/data/conversations/c/artifacts/j_1", relative: "conversations/c/artifacts/j_1" } }

  def stub_generator(stdout:, stderr: "")
    allow(Monadic::Workbench::ChatOutput).to receive(:run_folder).and_return(job)
    allow(Monadic::Workbench::ChatOutput).to receive(:take).and_return(nil)
    allow(Monadic::Workbench::ChatOutput).to receive(:drop_if_empty)
    allow(Monadic::Utils::ProgressBroadcaster).to receive(:with_progress) { |**_, &block| block.call }
    allow(host).to receive(:send_command) do |command:, container:, stdin: nil, log: true, **_, &block|
      commands << [command, container, stdin, log]
      block.call(stdout, stderr, double(success?: true))
    end
  end

  it "runs the generator with the request's settings and returns its JSON" do
    saved = { success: true, filename: "gemini_omni_a.mp4", videos: [{ filename: "gemini_omni_a.mp4" }] }
    stub_generator(stdout: "a stray line\n#{saved.to_json}\n")
    result = JSON.parse(host.generate_video_with_gemini(prompt: "a boat", aspect_ratio: "9:16", duration: 5,
                                                        negative_prompt: "people", session: session))
    expect(result).to include("success" => true, "filename" => "gemini_omni_a.mp4", "original_prompt" => "a boat")
    command, container, stdin, log = commands.first
    expect(container).to eq("ruby")
    # The settings are arguments; the prompts go on stdin; nothing is logged.
    expect(command).to eq(["video_generator_gemini.rb", "--text-from-stdin", "--aspect-ratio=9:16", "--duration=5",
                           "--out-dir=#{job[:path]}"])
    expect(JSON.parse(stdin)).to eq("prompt" => "a boat", "negative_prompt" => "people")
    expect(log).to be(false)
  end

  it "makes nothing without a run folder" do
    stub_generator(stdout: "{}")
    allow(Monadic::Workbench::ChatOutput).to receive(:run_folder).and_return(nil)
    result = JSON.parse(host.generate_video_with_gemini(prompt: "a boat"))
    expect(result["success"]).to be false
    expect(commands).to be_empty
  end

  it "reports a generator that printed no result" do
    stub_generator(stdout: "", stderr: "boom\n")
    result = JSON.parse(host.generate_video_with_gemini(prompt: "a boat"))
    expect(result["success"]).to be false
    expect(result["message"]).to include("gave no result", "boom")
  end

  it "answers to the Veo name and says which Veo settings Omni ignores" do
    stub_generator(stdout: { success: true, filename: "gemini_omni_b.mp4" }.to_json)
    result = JSON.parse(host.generate_video_with_veo(prompt: "a boat", duration_seconds: 6, veo_model: "quality", session: session))
    expect(result["success"]).to be true
    expect(result["note"]).to include("veo_model")
    expect(commands.first[0]).to include("--duration=6")
  end
end
