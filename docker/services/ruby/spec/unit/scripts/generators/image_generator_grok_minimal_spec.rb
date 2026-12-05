require 'spec_helper'

# In-process, like every generator spec. Two properties make that safe:
#
#   1. The script has a `__FILE__ == $PROGRAM_NAME` guard, so loading it does
#      not run the CLI — this spec used to spawn
#      `ruby image_generator_grok.rb -p "test prompt"`, which reached the real
#      xAI API and billed for a generated image on every full unit run.
#   2. GeneratorScriptLoader evaluates it inside its own module, so its
#      top-level helpers do not overwrite another script's same-named ones.
#
# no_network_spec.rb pins both properties for this directory.
GROK_IMAGE_SCRIPT = GeneratorScriptLoader.load("image_generator_grok.rb")

RSpec.describe "image_generator_grok.rb" do
  let(:script) { GROK_IMAGE_SCRIPT }

  describe "argument parsing" do
    it "collects prompt, operation, aspect ratio, images and model" do
      options = script.parse_options(["-p", "a cat", "-o", "edit", "-a", "16:9",
                                      "-i", "one.png", "-i", "two.png",
                                      "-m", "grok-imagine-image-2.0"])
      expect(options[:prompt]).to eq("a cat")
      expect(options[:operation]).to eq("edit")
      expect(options[:aspect_ratio]).to eq("16:9")
      expect(options[:images]).to eq(["one.png", "two.png"])
      expect(options[:model]).to eq("grok-imagine-image-2.0")
    end

    it "defaults to the generate operation with no images" do
      options = script.parse_options(["-p", "a cat"])
      expect(options[:operation]).to eq("generate")
      expect(options[:images]).to be_empty
      expect(options[:model]).to be_nil
    end
  end

  describe "validation" do
    it "requires a prompt" do
      expect(script.validate_options({ operation: "generate", images: [] }))
        .to include("A prompt is required")
    end

    it "requires an image for edit" do
      expect(script.validate_options({ prompt: "x", operation: "edit", images: [] }))
        .to include("At least one image is required")
    end

    it "caps edit input at five images" do
      expect(script.validate_options({ prompt: "x", operation: "edit", images: %w[a b c d e f] }))
        .to include("Maximum 5 images")
    end

    it "accepts a usable set of options" do
      expect(script.validate_options({ prompt: "x", operation: "generate", images: [] })).to be_nil
    end
  end

  describe "offline requests" do
    let(:client) { double("HTTP client") }

    before do
      allow(File).to receive(:read).and_call_original
      ["/monadic/config/env", "#{Dir.home}/monadic/config/env"].each do |path|
        allow(File).to receive(:read).with(path).and_return("XAI_API_KEY=test-key\n")
      end
      allow(HTTP).to receive(:headers).and_return(client)
      allow(client).to receive(:timeout).with(120).and_return(client)
      # Stop at transport with a handled exception; no image file is written.
      allow(client).to receive(:post).and_raise(HTTP::Error, "offline stop")
    end

    it "rejects six images before resolving, encoding or making a request" do
      expect(script).not_to receive(:resolve_image_path)
      expect(script).not_to receive(:encode_image_as_data_uri)
      expect(HTTP).not_to receive(:headers)
      result = script.generate_image("x", operation: "edit", images: %w[a b c d e f])
      expect(result[:success]).to be(false)
      expect(result[:message]).to start_with("❌ Maximum 5 images")
    end

    it "accepts five images and carries quality into an edit request" do
      images = %w[a b c d e]
      expect(script.validate_options(prompt: "x", operation: "edit", images: images)).to be_nil
      images.each do |path|
        allow(script).to receive(:resolve_image_path).with(path).and_return(path)
        allow(script).to receive(:encode_image_as_data_uri).with(path).and_return("data:image/png;base64,fixture")
      end
      script.generate_image("x", operation: "edit", images: images, quality: "medium")
      expect(client).to have_received(:post).with("https://api.x.ai/v1/images/edits",
        json: hash_including(quality: "medium", images: array_including(hash_including(type: "image_url"))))
      expect(client).to have_received(:post) { |_url, json:| expect(json[:images].size).to eq(5) }
    end

    %w[low medium high auto].each do |quality|
      it "carries #{quality} and the expanded ratio from the CLI to the request" do
        GeneratorScriptLoader.run_cli("image_generator_grok.rb", ["-p", "x", "-q", quality, "-a", "5:2"])
        expect(client).to have_received(:post).with("https://api.x.ai/v1/images/generations",
          json: hash_including(quality: quality, aspect_ratio: "5:2"))
      end
    end

    it "omits unspecified quality" do
      GeneratorScriptLoader.run_cli("image_generator_grok.rb", ["-p", "x"])
      expect(client).to have_received(:post) { |_url, json:| expect(json).not_to have_key(:quality) }
    end

    it "rejects unsupported quality before the request" do
      expect(HTTP).not_to receive(:headers)
      expect(script.generate_image("x", quality: "xhigh")[:message]).to include("Invalid quality")
    end

    # A caller that promised one request (--tries=1) gets one: none after
    # an answer that was an error (with the default model in place of the
    # one asked for), and none after a failure while the answer was read.
    describe "the requests it may send" do
      let(:refused) { double("response", status: double(success?: false), body: '{"error":{"message":"no such model"}}') }
      let(:broken) { double("response", status: double(success?: true), body: "not json") }

      before do
        allow(script).to receive(:default_grok_image_model).and_return("default-image-model")
        allow(script).to receive(:sleep)
        allow($stdout).to receive(:puts)
      end

      let(:posts) { [] }

      # Every request is answered with answer; posts holds the model of each.
      def answering(answer)
        allow(client).to receive(:post) do |_url, json:|
          posts << json[:model]
          answer
        end
      end

      it "takes the count from the command line" do
        expect(script.parse_options(["-p", "x", "--tries=1"])[:tries]).to eq(1)
        expect(script.parse_options(["-p", "x"])[:tries]).to be_nil
      end

      it "asks the default model once more when the model asked for was refused, unless one request was promised" do
        answering(refused)
        script.generate_image("x", model: "other-image-model")
        expect(posts).to eq(%w[other-image-model default-image-model])
      end

      it "asks no other model when one request was promised" do
        answering(refused)
        result = script.generate_image("x", model: "other-image-model", tries: 1)
        expect(posts).to eq(%w[other-image-model])
        expect(result[:success]).to be(false)
      end

      it "sends again after a failure while the answer is read, as many times as it may" do
        answering(broken)
        script.generate_image("x", model: "default-image-model")
        expect(posts.size).to eq(3)
      end

      it "sends once when one request was promised, and twice when two were" do
        answering(broken)
        expect(script.generate_image("x", model: "default-image-model", tries: 1)[:success]).to be(false)
        expect(posts.size).to eq(1)
        script.generate_image("x", model: "default-image-model", tries: 2)
        expect(posts.size).to eq(3)
      end
    end
  end

  describe "image model resolution" do
    it "falls back to the provider default for blank or unknown names" do
      default = script.default_grok_image_model
      expect(script.resolve_grok_image_model(nil)).to eq(default)
      expect(script.resolve_grok_image_model("  ")).to eq(default)
      expect(script.resolve_grok_image_model("grok-imagine-image-nonexistent")).to eq(default)
    end

    it "keeps a model that the SSOT lists" do
      known = script.grok_image_models
      skip "no image models configured" if known.empty?

      expect(script.resolve_grok_image_model(known.last)).to eq(known.last)
    end
  end

  describe "account id scrubbing" do
    it "removes a team UUID from an API error message" do
      msg = "The model foo does not exist or your team " \
            "00000000-1111-2222-3333-444444444444 does not have access to it."
      out = script.scrub_account_ids(msg)
      expect(out).not_to include("00000000-1111-2222-3333-444444444444")
      expect(out).to include(Monadic::Utils::ErrorFormatter::REDACTION)
      # The rest of the message still explains what went wrong.
      expect(out).to include("does not have access")
    end

    it "leaves messages without identifiers untouched" do
      expect(script.scrub_account_ids("Rate limit exceeded")).to eq("Rate limit exceeded")
    end
  end
end
