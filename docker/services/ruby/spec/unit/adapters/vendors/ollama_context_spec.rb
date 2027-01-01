# frozen_string_literal: true

require "spec_helper"
require_relative "../../../../lib/monadic/adapters/vendors/ollama_helper"

# Ollama drops the beginning of a request longer than the context its model is
# loaded with. The stand-in loads a model as Ollama does: with the context a
# request asks for, or its default, and anew when that is another.
RSpec.describe "The context asked of Ollama" do
  let(:default) { 4096 }
  let(:most) { 131_072 }
  let(:loaded) { {} }
  let(:loads) { [] }
  let(:answers) { true }

  def answer(body, success: true)
    double("response", status: double("status", success?: success), body: JSON.generate(body), flush: nil)
  end

  def running_now
    { "models" => loaded.map { |name, context| { "name" => name, "context_length" => context } } }
  end

  def load_with(name, context)
    context ||= default
    return if loaded[name] == context

    loads << context
    loaded[name] = context
  end

  before do
    allow(OllamaHelper).to receive(:context_for).and_call_original
    client = double("http")
    allow(HTTP).to receive(:timeout).and_return(client)
    allow(client).to receive(:get).with("http://ollama.test/api/ps") do
      answer(running_now, success: answers)
    end
    allow(client).to receive(:post).with("http://ollama.test/api/generate", json: { "model" => kind_of(String) }) do |_, json:|
      load_with(json["model"], nil)
      answer({})
    end
    allow(OllamaHelper).to receive(:find_endpoint).and_return("http://ollama.test/api")
    allow(OllamaHelper).to receive(:fetch_model_capabilities).and_return({ context_length: most })
  end

  # A request of a chat: what it asks for, and the model loaded for it.
  def request(model)
    OllamaHelper.context_for(model).tap { |context| load_with(model, context) }
  end

  it "is long enough for an app where the default is shorter, and stays so" do
    expect(Array.new(3) { request("small:8b") }).to eq([OllamaHelper::MIN_CONTEXT] * 3)
    expect(loads).to eq([4096, OllamaHelper::MIN_CONTEXT])
  end

  context "when the default is longer" do
    let(:default) { 32_768 }

    it "is the default, loaded once" do
      expect(Array.new(2) { request("large:20b") }).to eq([32_768, 32_768])
      expect(loads).to eq([32_768])
    end
  end

  context "when the model goes no further" do
    let(:most) { 8192 }

    it "is as long as the model goes" do
      expect(request("short:1b")).to eq(8192)
    end
  end

  it "is the longer one the model is loaded with, which is not loaded again" do
    loaded["used:7b"] = 65_536
    expect(request("used:7b")).to eq(65_536)
    expect(loads).to eq([])
  end

  it "finds a model named without its tag" do
    loaded["plain:latest"] = 20_000
    expect(OllamaHelper.context_for("plain")).to eq(20_000)
  end

  {
    "the server refuses to say" => [{}, false],
    "the model is there without its context" => [{ "models" => [{ "name" => "small:8b" }] }, true],
    "a model in the list has no name" => [{ "models" => [{ "context_length" => 4096 }] }, true],
    "the list is not one" => [{ "models" => [nil] }, true],
    "the answer is not one" => [[], true]
  }.each do |what, (body, success)|
    context "when #{what}" do
      let(:answers) { success }
      let(:running_now) { body }

      it "is not said, and no model is loaded" do
        expect(OllamaHelper.context_for("small:8b")).to be_nil
        expect(loads).to eq([])
      end
    end
  end

  it "is not said when how far the model goes is not known" do
    [nil, {}, { context_length: 0 }].each do |told|
      allow(OllamaHelper).to receive(:fetch_model_capabilities).and_return(told)
      expect(OllamaHelper.context_for("small:8b")).to be_nil
    end
  end

  it "is not said when Ollama cannot be reached" do
    allow(OllamaHelper).to receive(:find_endpoint).and_return(nil)
    expect(OllamaHelper.context_for("small:8b")).to be_nil
    allow(OllamaHelper).to receive(:find_endpoint).and_return("http://ollama.test/api")
    allow(HTTP).to receive(:timeout).and_raise(HTTP::TimeoutError)
    expect(OllamaHelper.context_for("small:8b")).to be_nil
  end
end
