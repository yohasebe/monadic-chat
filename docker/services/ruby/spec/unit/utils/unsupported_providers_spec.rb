# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require_relative "../../../lib/monadic/utils/model_spec"
require_relative "../../../lib/monadic/utils/tts_provider"
require_relative "../../../lib/monadic/utils/provider_capabilities"
require_relative "../../../lib/monadic/utils/provider_model_cache"
require_relative "../../../lib/monadic/utils/stt_utils"
require_relative "../../../lib/monadic/second_opinion/targets"
require_relative "../../../lib/monadic/agents/ai_user_agent"
require_relative "../../../lib/monadic/shared_tools/parallel_dispatch"
require_relative "../../../lib/monadic/mcp/conduit"

module MonadicHelper
end unless defined?(MonadicHelper)

# unsupportedProviders (model_spec.js) is the one switch that keeps a
# provider out of use: its apps are not loaded, its speech choices resolve to
# nothing, and no path sends it a request. Offering every provider brings
# each of them back. The examples list Cohere and Mistral there, whatever
# the table lists now.
RSpec.describe "Providers that are not offered" do
  let(:model_spec) { Monadic::Utils::ModelSpec }
  let(:config) { MonadicDSL::ProviderConfig }

  before { offer_all_but("cohere", "mistral") }

  it "are named in the table by their providerDefaults keys" do
    allow(model_spec).to receive(:unsupported_providers).and_call_original
    expect(model_spec.unsupported_providers).to all(satisfy { |p| model_spec.load_provider_defaults.key?(p) })
    expect(%w[cohere mistral]).to all(satisfy { |p| model_spec.load_provider_defaults.key?(p) })
  end

  it "are not offered under any of their names, and the others are" do
    expect(%w[cohere Cohere mistral Mistral command]).to all(satisfy { |name| !config.offered?(name) })
    expect(%w[openai anthropic claude gemini google xai grok deepseek ollama]).to all(satisfy { |name| config.offered?(name) })
    expect(config.offered_providers.keys).not_to include("cohere", "mistral")
  end

  describe "their apps" do
    before(:all) { TestAppLoader.load_all_apps }

    def declared(name)
      Object.const_get(name).instance_variable_get(:@settings)
    end

    it "are not loaded, while the apps of the others are" do
      expect(config.offered_app?(declared("ChatCohere"))).to be(false)
      expect(config.offered_app?(declared("ChatMistral"))).to be(false)
      expect(config.offered_app?(declared("ChatOpenAI"))).to be(true)

      hidden = MonadicApp.subclasses.reject { |klass| config.offered_app?(klass.instance_variable_get(:@settings)) }
      providers = hidden.map { |klass| config.new(klass.instance_variable_get(:@settings)[:provider]).standard_key }
      expect(providers.uniq).to contain_exactly("cohere", "mistral")
    end

    it "are loaded when every provider is offered" do
      offer_every_provider
      expect(config.offered_app?(declared("ChatCohere"))).to be(true)
      expect(config.offered_app?(declared("ChatMistral"))).to be(true)
    end
  end

  it "are not asked for their model lists" do
    cache = Monadic::Utils::ProviderModelCache
    cache.clear("cohere")
    asked = false
    models = cache.fetch("cohere", fallback: ["command-spec"]) { asked = true; ["listed"] }
    expect(asked).to be(false)
    expect(models).to include("command-spec")
  ensure
    cache.clear("cohere")
  end

  describe "speech" do
    let(:host) { Class.new { include InteractionUtils }.new }

    it "a saved text-to-speech choice of theirs resolves to nothing" do
      expect(Monadic::Utils::TtsProvider.choice("mistral")).to be_nil
      offer_every_provider
      expect(Monadic::Utils::TtsProvider.choice("mistral")).to include(provider: "mistral")
    end

    it "a speech-to-text model of theirs is refused, not sent to another provider" do
      expect(host.stt_request_model("cohere-transcribe-2.0")).to be_nil
      expect(host.stt_request_model("voxtral-mini-transcribe-3-0")).to be_nil
      expect(host.stt_request_model("gemini-3.8-flash")).to eq("gemini-3.8-flash")
      expect(host).not_to receive(:send)
      result = host.stt_api_request("audio", "webm", "auto", "cohere-transcribe-2.0")
      expect(result).to include("type" => "error")
      expect(result["content"]).to include("not available")

      offer_every_provider
      expect(host.stt_request_model("cohere-transcribe-2.0")).to eq("cohere-transcribe-2.0")
      expect(host.stt_request_model("cohere-transcribe-03-2026")).to eq("cohere-transcribe-2.0")
    end
  end

  it "do not analyze images, and their keys do not make image analysis available" do
    caps = Monadic::Utils::ProviderCapabilities
    expect(caps.resolve(:image, "cohere", { "COHERE_API_KEY" => "k" })[:error]).to include("not available")
    expect(caps.resolve(:image, "mistral", { "MISTRAL_API_KEY" => "k" })[:error]).to include("not available")
    expect(caps.any_configured?(:image, { "COHERE_API_KEY" => "k", "MISTRAL_API_KEY" => "k" })).to be(false)
    expect(caps.any_configured?(:image, { "OPENAI_API_KEY" => "k" })).to be(true)
  end

  describe "second opinion" do
    it "is not asked of them" do
      app = double("app", settings: { provider: "openai" })
      stub_const("APPS", { "ChatOpenAI" => app })
      stub_const("CONFIG", { "COHERE_API_KEY" => "k", "MISTRAL_API_KEY" => "k", "GEMINI_API_KEY" => "k" })
      expect(Monadic::SecondOpinion::Targets.for_app("ChatOpenAI")).to eq(%w[gemini])
      offer_every_provider
      expect(Monadic::SecondOpinion::Targets.for_app("ChatOpenAI")).to eq(%w[gemini mistral cohere])
    end
  end

  describe "AI User" do
    let(:agent) { Class.new { include AIUserAgent }.new }

    it "finds no app of theirs to write with" do
      app = double("app", settings: { "group" => "Cohere", "display_name" => "Chat" })
      stub_const("APPS", { "ChatCohere" => app })
      stub_const("CONFIG", { "COHERE_API_KEY" => "k" })
      expect(agent.send(:find_chat_app_for_provider, "cohere")).to be_nil
      offer_every_provider
      expect(agent.send(:find_chat_app_for_provider, "cohere")).to eq(["ChatCohere", app])
    end
  end

  describe "parallel dispatch" do
    let(:app) do
      Class.new do
        include MonadicSharedTools::ParallelDispatch

        def resolve_provider_config
          MonadicSharedTools::ParallelDispatch::PROVIDER_CONFIG["CohereHelper"]
        end
      end.new
    end

    it "sends their subtasks nowhere" do
      allow(app).to receive(:send_parallel_progress)
      expect(app).not_to receive(:sub_agent_api_call)
      result = app.dispatch_parallel_tasks(tasks: [{ "id" => "t1", "prompt" => "p" }],
                                           session: { parameters: { "model" => "command-spec" } })
      expect(result).to start_with("ERROR:")
    end
  end

  describe "Monadic Conduit" do
    around do |example|
      Dir.mktmpdir("conduit-shared-") do |dir|
        @conduit_data = File.realpath(dir)
        example.run
      end
    end

    before do
      allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@conduit_data)
      allow(Monadic::Utils::Environment).to receive(:shared_volume).and_return(@conduit_data)
    end

    it "does not list them or send them a query" do
      listed = Monadic::MCP::Conduit.call("monadic_list_models", {})[:providers].map { |p| p[:provider] }
      expect(listed).not_to include("cohere", "mistral")
      expect(listed).to include("openai")
      expect { Monadic::MCP::Conduit.call("monadic_query", { "provider" => "mistral", "message" => "hi" }) }
        .to raise_error(/not available/)
    end
  end
end
