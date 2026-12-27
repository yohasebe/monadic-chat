# frozen_string_literal: true

require 'spec_helper'
require 'monadic/utils/meta_live_backend'

RSpec.describe Monadic::MetaLiveBackend do
  let(:model) { SystemDefaults.get_default_model("meta") }
  let(:tool) { { type: "function", name: "look", description: "Looks", parameters: { type: "object", properties: {} }, strict: false } }
  let(:posts) { [] }
  let(:response) { { "status" => "completed", "output" => [] } }
  let(:status) { 200 }

  def backend(**more)
    described_class.new(**{ model: model, instructions: "Be brief.", tools: [tool], api_key: "key-Dunmoor" }.merge(more))
  end

  before do
    client = double("http")
    allow(HTTP).to receive(:auth).with("Bearer key-Dunmoor").and_return(client)
    allow(client).to receive(:timeout).and_return(client)
    allow(client).to receive(:post) do |url, json:|
      posts << [url, json]
      double(status: HTTP::Response::Status.new(status), body: response.to_json)
    end
  end

  it "asks a chat's address for what was said, with the tools, and keeps nothing there" do
    input = backend.input_of([["user", "What is on the board?"]])
    backend(web_search: true).ask(input)
    url, body = posts.first
    expect(url).to eq("https://api.meta.ai/v1/responses")
    expect(body).to include("model" => model, "store" => false, "stream" => false, "parallel_tool_calls" => false)
    expect(body["tools"].map { |one| one["name"] || one["type"] }).to eq(%w[look web_search])
    expect(body["input"].map { |one| one["role"] }).to eq(%w[system user system])
    expect(body["input"].first.to_s).to include("Be brief.")
    expect(body).not_to have_key("tool_choice")
    expect(backend.body(input, last: true)["tool_choice"]).to eq("none")
    expect(backend.body(input)["tools"].size).to eq(1)
  end

  context "when the reply has a call" do
    let(:response) do
      { "status" => "completed", "output" => [
        { "type" => "reasoning", "id" => "r1", "encrypted_content" => "x" },
        { "type" => "function_call", "id" => "f1", "call_id" => "c1", "name" => "look", "arguments" => "{}", "status" => "completed" }
      ] }
    end

    it "gives the call, and what goes back with its result" do
      reply = backend.ask([])
      expect(reply.calls.map { |call| call["call_id"] }).to eq(["c1"])
      expect(reply.items.map { |item| item["type"] }).to eq(%w[reasoning function_call])
      expect(reply.items.last).not_to have_key("status")
    end
  end

  it "asks nothing of a model that is not offered" do
    expect(backend(model: "#{model}-contributor").ask([]).error).to eq("model")
    expect(posts).to eq([])
  end

  context "when the provider refuses" do
    let(:status) { 400 }

    it "says the status alone" do
      expect(backend.ask([]).error).to eq("status 400")
      expect(posts.size).to eq(1)
    end
  end

  it "has the key in no text made of it" do
    expect(backend.inspect).not_to include("Dunmoor")
  end
end
