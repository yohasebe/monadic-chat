# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "base64"

# The Meta generators in-process: what they send, that they send it once, and
# what they answer. No request leaves (HttpClient is stubbed).
RSpec.describe "Meta's generators" do
  let(:png) { "\x89PNG\r\n\x1a\n".b + ("\0" * 16) }
  let(:posts) { [] }
  let(:gets) { [] }
  let(:answers) { [] }
  let(:states) { [] }
  let(:client) { double("client") }

  def reply(code, body)
    double("response", status: double(success?: code < 400, code: code), body: body.is_a?(String) ? body : JSON.generate(body))
  end

  before do
    allow(Monadic::Utils::SecretReferences).to receive(:config_value).with("META_API_KEY").and_return("test-key")
    %i[generation rest download].each { |kind| allow(Monadic::Utils::HttpClient).to receive(kind).and_return(client) }
    allow(client).to receive(:headers) do |given|
      expect(given).to eq("Authorization" => "Bearer test-key")
      client
    end
    allow(client).to receive(:post) do |url, json:|
      posts << [url, json]
      answer = answers.shift
      answer.is_a?(Exception) ? raise(answer) : answer
    end
    allow(client).to receive(:get) do |url|
      gets << url
      answer = states.shift
      answer.is_a?(Exception) ? raise(answer) : answer
    end
  end

  describe "image_generator_meta.rb" do
    let(:script) { GeneratorScriptLoader.load("image_generator_meta.rb") }
    let(:written) { [] }

    before do
      allow(Monadic::Workbench::JobOutput).to receive(:write!) { |dir, name, bytes| written << [dir, name, bytes] }
      allow(Monadic::Workbench::JobOutput).to receive(:read_input).with("/job/in/a.png", job: "/job").and_return(png)
    end

    def make(**given)
      script.generate_image({ operation: "generate", prompt: "A fox", out_dir: "/job/out", job_inputs: [] }.merge(given))
    end

    it "asks for one PNG and keeps it in the run's folder" do
      answers << reply(200, { data: [{ b64_json: Base64.strict_encode64(png) }] })
      result = make(size: "1536x1024")

      expect(posts).to eq([["https://api.meta.ai/v1/images/generations",
                            { model: Monadic::Utils::ModelSpec.default_image_model("meta"), prompt: "A fox", n: 1,
                              output_format: "png", size: "1536x1024" }]])
      expect(result).to include(success: true, filename: written.first[1])
      expect(written.first).to match(["/job/out", /\A\d+_\h{8}\.png\z/, png])
    end

    it "sends the run's image with an edit, and nothing for an input that is no image" do
      answers << reply(200, { data: [{ b64_json: "AAAA" }] })
      make(operation: "edit", job_inputs: ["/job/in/a.png"])
      expect(posts.first.first).to end_with("/images/edits")
      expect(posts.first.last[:images]).to eq([{ image_url: "data:image/png;base64,#{Base64.strict_encode64(png)}" }])

      allow(Monadic::Workbench::JobOutput).to receive(:read_input).and_return("text")
      expect(make(operation: "edit", job_inputs: ["/job/in/a.png"])).to include(success: false)
      expect(posts.size).to eq(1)
    end

    it "sends the images of an edit in the order they were given" do
      other = png + "other".b
      allow(Monadic::Workbench::JobOutput).to receive(:read_input).with("/job/in/b.png", job: "/job").and_return(other)
      answers << reply(200, { data: [{ b64_json: "AAAA" }] })
      make(operation: "edit", job_inputs: ["/job/in/b.png", "/job/in/a.png"])

      sent = [other, png].map { |bytes| { image_url: "data:image/png;base64,#{Base64.strict_encode64(bytes)}" } }
      expect(posts.first.last[:images]).to eq(sent)
    end

    it "takes at most 10 images to edit" do
      edit = { operation: "edit", prompt: "x", out_dir: "/x" }
      expect(script.options_error(**edit, job_inputs: ["a.png"] * 11)).to eq("At most 10 images can be edited")
      expect(script.options_error(**edit, job_inputs: ["a.png"] * 10)).not_to include("At most")
    end

    it "sends a request once, whatever comes back" do
      refused = reply(400, { error: { message: "Not allowed", code: "content_policy_violation" } })
      [[refused, "Not allowed"], [reply(503, "busy"), "Meta answered with status 503"],
       [reply(200, { data: [] }), "Meta returned no image"], [HTTP::TimeoutError.new("slow"), "slow"]].each do |answer, said|
        posts.clear
        answers.replace([answer])
        expect(make).to eq({ success: false, message: said })
        expect(posts.size).to eq(1)
      end
      expect(written).to be_empty
    end

    it "sends nothing without a key, a prompt or an image to edit" do
      allow(Monadic::Utils::SecretReferences).to receive(:config_value).and_return(nil)
      expect(make).to include(success: false)
      expect(script.options_error(operation: "generate", prompt: " ", out_dir: "/x", job_inputs: [])).to include("prompt")
      expect(script.options_error(operation: "edit", prompt: "x", out_dir: "/x", job_inputs: [])).to include("image is required")
      expect(posts).to be_empty
    end
  end

  describe "video_generator_meta.rb" do
    let(:script) { GeneratorScriptLoader.load("video_generator_meta.rb") }

    around do |example|
      Dir.mktmpdir { |dir| (@shared = File.realpath(dir)) && example.run }
    end

    before do
      allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@shared)
      Dir.mkdir(File.join(@shared, "run"))
      allow(script).to receive(:sleep)
    end

    let(:done) { reply(200, { id: "video_1", status: "completed" }) }
    let(:working) { reply(200, { id: "video_1", status: "in_progress" }) }

    def make(**given)
      script.generate_video({ prompt: "Waves", duration: 5, max_wait: 100, out_dir: File.join(@shared, "run") }.merge(given))
    end

    it "asks for one video, waits for it and saves it in the run's folder" do
      answers << reply(200, { id: "video_1", status: "queued" })
      states.push(working, HTTP::Error.new("once"), done, reply(200, "MP4"))
      result = make

      expect(posts).to eq([["https://api.meta.ai/v1/videos",
                            { model: Monadic::Utils::ModelSpec.default_video_model("meta"), prompt: "Waves", duration: 5,
                              resolution: "720p", ratio: "16:9" }]])
      expect(gets.last).to eq("https://api.meta.ai/v1/videos/video_1/content")
      expect(File.binread(File.join(@shared, "run", result[:filename]))).to eq("MP4")
    end

    it "starts from the image given, in its proportions" do
      File.binwrite(File.join(@shared, "run", "in.png"), png)
      answers << reply(400, { error: { message: "no" } })
      make(image: "run/in.png")

      expect(posts.first.last).to include(ratio: "auto", prompt: "Waves\nThe video starts from @Image1.",
                                          reference_images: [{ image_url: "data:image/png;base64,#{Base64.strict_encode64(png)}" }])
    end

    it "asks once and says why there is no video" do
      may = "Meta may have made the video all the same: it may be charged, and is kept there for 30 days"
      failed = reply(200, { id: "video_1", status: "failed", error: { message: "Blocked", code: "content_policy_violation" } })
      queued = reply(200, { id: "video_1" })
      [[reply(400, { error: { message: "Bad ratio" } }), [], "Bad ratio"], [queued, [failed], "Blocked"],
       [queued, [reply(500, "")] * 5, "The state of the video could not be read. #{may}"],
       [queued, [working] * 10, "The video was not ready after 100 seconds. #{may}"],
       [reply(200, { id: "../x" }), [], "Meta named no video"]].each do |answer, checks, said|
        posts.clear
        answers.replace([answer])
        states.replace(checks)
        expect(make).to eq({ success: false, error: said })
        expect(posts.size).to eq(1)
      end
    end

    it "takes 4 to 30 seconds and a folder of the shared folder" do
      usable = { prompt: "x", duration: 4, out_dir: File.join(@shared, "run") }
      expect(script.options_error(usable)).to be_nil
      [{ duration: 3 }, { duration: 31 }, { aspect_ratio: "2:1" }, { out_dir: "/etc" }, { out_dir: nil }].each do |given|
        expect(script.options_error(usable.merge(given))).to be_a(String), given.inspect
      end
    end
  end
end
