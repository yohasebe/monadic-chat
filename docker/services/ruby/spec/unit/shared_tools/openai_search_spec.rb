# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../../lib/monadic/shared_tools/openai_search"

RSpec.describe Monadic::SharedTools::OpenAISearch do
  let(:api_key) { "sk-spec-openai-key" }

  # Every request made, as [url, headers, body]; each answered with reply
  # ([status, body]).
  def stub_requests(reply)
    sent = []
    chain = double("http")
    allow(HTTP).to receive(:timeout).and_return(chain)
    allow(HTTP).to receive(:headers).and_return(chain)
    allow(chain).to receive(:timeout).and_return(chain)
    allow(chain).to receive(:headers) do |headers|
      @headers = headers
      chain
    end
    allow(chain).to receive(:post) do |url, json:|
      sent << [url.to_s, @headers, JSON.parse(JSON.generate(json))]
      status, body = reply
      text = body.is_a?(String) ? body : JSON.generate(body)
      double("res", status: HTTP::Response::Status.new(status), body: double(to_s: text))
    end
    sent
  end

  let(:found) do
    { "output" => [
      { "type" => "web_search_call", "status" => "completed" },
      { "type" => "message", "content" => [
        { "type" => "output_text", "text" => "Ruby 9 came out on 2 January.",
          "annotations" => [
            { "type" => "url_citation", "title" => "Ruby news", "url" => "https://example.com/ruby" },
            { "type" => "url_citation", "title" => "Ruby news again", "url" => "https://example.com/ruby" },
            { "type" => "file_citation", "file_id" => "f_1" }
          ] }
      ] }
    ] }
  end

  it "sends the query to OpenAI's Responses API with its web search tool and the key in the header" do
    sent = stub_requests([200, found])
    described_class.search(query: " ruby release ", api_key: api_key, model: "model-x")

    expect(sent.size).to eq(1)
    url, headers, body = sent.first
    expect(url).to eq("https://api.openai.com/v1/responses")
    expect(headers["Authorization"] == "Bearer #{api_key}").to be(true)
    expect(body).to include("model" => "model-x", "input" => "ruby release", "store" => false,
                            "tools" => [{ "type" => "web_search" }])
    expect(body["instructions"]).to eq(described_class::INSTRUCTIONS)
  end

  it "searches with the default OpenAI chat model unless one is given" do
    allow(Monadic::Utils::ModelSpec).to receive(:default_chat_model).with("openai").and_return("model-default")
    sent = stub_requests([200, found])
    described_class.search(query: "ruby", api_key: api_key)
    expect(sent.first.last["model"]).to eq("model-default")
  end

  it "gives the model the answer and each cited page once" do
    stub_requests([200, found])
    expect(described_class.search(query: "ruby", api_key: api_key, model: "model-x"))
      .to eq("query" => "ruby", "answer" => "Ruby 9 came out on 2 January.",
             "sources" => [{ "title" => "Ruby news", "url" => "https://example.com/ruby" }],
             "websearch_agent" => "openai")
  end

  it "keeps the answer and its sources within their limits" do
    long = found.dup
    notes = Array.new(20) { |i| { "type" => "url_citation", "title" => "t#{i}", "url" => "https://example.com/#{i}" } }
    long["output"] = [{ "type" => "message", "content" => [{ "type" => "output_text", "text" => "a" * 9000,
                                                                "annotations" => notes }] }]
    stub_requests([200, long])
    result = described_class.search(query: "ruby", api_key: api_key, model: "model-x")
    expect(result["answer"].length).to eq(described_class::MAX_ANSWER_LENGTH)
    expect(result["sources"].size).to eq(described_class::MAX_SOURCES)
  end

  it "sends nothing for an empty or too long query, or without a key" do
    sent = stub_requests([200, found])
    expect(described_class.search(query: "  ", api_key: api_key, model: "model-x")["error"]).to include("empty")
    expect(described_class.search(query: "q" * (described_class::MAX_QUERY_LENGTH + 1), api_key: api_key,
                                  model: "model-x")["error"]).to include("characters or fewer")
    expect(described_class.search(query: "ruby", api_key: " ", model: "model-x")["error"]).to include("OPENAI_API_KEY")
    expect(sent).to be_empty
  end

  it "says so when the search gave no answer" do
    stub_requests([200, { "output" => [{ "type" => "web_search_call" }] }])
    expect(described_class.search(query: "ruby", api_key: api_key, model: "model-x")["error"]).to include("no answer")
  end

  it "logs a failed request by its status alone, with nothing of the query" do
    logged = []
    allow(Monadic::Utils::ExtraLogger).to receive(:log) { |&block| logged << block.call }
    stub_requests([500, { "error" => { "message" => "could not search for secret-topic-xyz" } }])
    described_class.search(query: "secret-topic-xyz", api_key: api_key, model: "model-x")

    expect(logged).to eq(["[OpenAI] search API error: HTTP 500"])
  end

  it "gives the API's message for a failed request, without the key" do
    stub_requests([401, { "error" => { "message" => "Incorrect API key provided: #{api_key}" } }])
    error = described_class.search(query: "ruby", api_key: api_key, model: "model-x")["error"]
    expect(error).to include("OpenAI search error", "401")
    expect(error).not_to include(api_key)
  end
end
