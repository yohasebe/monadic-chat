# frozen_string_literal: true

require "spec_helper"
%w[openai claude gemini grok meta mistral cohere deepseek ollama].each do |name|
  require_relative "../../../../lib/monadic/adapters/vendors/#{name}_helper"
end

# A word the user hides while a failed request waits to be sent again: it is
# in nothing sent from then on.
RSpec.describe "A word hidden before a request is sent again" do
  added = "Ada Lovelace"
  providers = {
    OpenAIHelper => %w[openai OPENAI_API_KEY], ClaudeHelper => %w[anthropic ANTHROPIC_API_KEY],
    GeminiHelper => %w[gemini GEMINI_API_KEY], GrokHelper => %w[xai XAI_API_KEY], MetaHelper => %w[meta META_API_KEY],
    MistralHelper => %w[mistral MISTRAL_API_KEY], CohereHelper => %w[cohere COHERE_API_KEY],
    DeepSeekHelper => %w[deepseek DEEPSEEK_API_KEY], OllamaHelper => ["ollama", nil]
  }
  words = Monadic::Utils::Privacy::Words

  after { words::LOCK.synchronize { words::TABLES.clear } }

  # The bodies posted when every request fails (busy: the server answers
  # 503; offline: no answer comes), the block run as the first one does.
  def posted(mod, provider, key, failure, table:, ask: nil)
    model = provider == "ollama" ? "local-model" : Monadic::Utils::ModelSpec.get_provider_models(provider, "chat").first
    allow(OllamaHelper).to receive_messages(find_endpoint: "http://localhost:11434/api",
                                            fetch_model_capabilities: { capabilities: %w[completion] })
    stub_const("APPS", { "SpecApp" => Struct.new(:settings).new({ "tools" => [], tools: [] }) })
    stub_const("CONFIG", { key => "k" })
    helper = Class.new(MonadicApp) { include mod }.new
    allow(helper).to receive(:sleep)
    session = { parameters: { "app_name" => "SpecApp", "model" => model, "context_size" => "5", "max_tokens" => "100",
                              "message" => "Who is Ada Lovelace?", "temperature" => "0.5" },
                messages: [{ "role" => "system", "text" => "S", "active" => true }] }
    Monadic::Workspace::Chats.start_new!(session)
    Monadic::Utils::Privacy::Words.start!(session).confirm!("Grace Hopper", "PERSON") if table
    bodies = []
    chain = double("http")
    allow(chain).to receive_messages(timeout: chain, headers: chain, via: chain)
    allow(chain).to receive(:post) do |_uri, json:|
      bodies << JSON.generate(json)
      yield session if block_given? && bodies.size == 1
      raise HTTP::ConnectionError, "offline" if failure == :offline

      double("res", status: HTTP::Response::Status.new(503), body: "{}", code: 503, headers: {})
    end
    listed = double("res", status: HTTP::Response::Status.new(200), body: '{"models":[{"name":"local-model"}]}', code: 200)
    allow(chain).to receive(:get).and_return(listed)
    allow(HTTP).to receive_messages(headers: chain, timeout: chain)
    shown = []
    ask ? ask.call(helper, session) : helper.api_request("user", session) { |message| shown << message }
    [bodies, shown]
  end

  # The chat's page connected again meanwhile: the session of the new
  # connection is the one that is marked as hiding words.
  providers.each do |mod, (provider, key)|
    failure = mod == MistralHelper ? :offline : :busy
    it "#{mod.name}, hidden through another connection of the chat: is not sent" do
      bodies, = posted(mod, provider, key, failure, table: false) do |session|
        words.start!(another_connection(session)).confirm!(added, "PERSON")
      end
      expect(bodies.size).to eq(1)
    end
  end

  def another_connection(session)
    {}.tap { |other| Monadic::Workspace::Chats.resume!(other, session[Monadic::Workspace::Chats::SESSION_KEY]) }
  end

  it "says nothing of the texts of a chat about a request that is not for one, made while they are sent" do
    session = {}.tap { |s| Monadic::Workspace::Chats.start_new!(s) }
    words.sending(session, nil) do
      words.start!(session).confirm!(added, "PERSON")
      inner = words.sending(Monadic::Utils::Privacy::Outbound::NOT_FOR_A_CHAT, nil) { words.sending_current? }
      expect([inner, words.sending_current?]).to eq([true, false])
      expect { words.sending(session, nil) { raise "stopped" } }.to raise_error("stopped")
      expect(words.sending_current?).to be(false)
    end
    expect(words.sending_current?).to be(true)
  end

  # Texts of a chat that a request of another kind sends (Words.sending).
  providers.each do |mod, (provider, key)|
    { "with a table" => true, "without one" => false }.each do |chat, table|
      it "#{mod.name}, asked with texts of a chat #{chat}: is not sent" do
        send_texts = lambda do |helper, session|
          snapshot = words.table(session)&.snapshot
          query = { "messages" => [{ "role" => "user", "content" => "Who is #{added}?" }] }
          words.sending(session, snapshot) { helper.send_query(query, model: session[:parameters]["model"]) }
        rescue Monadic::Utils::Privacy::Outbound::Refused
          nil
        end
        unchanged, = posted(mod, provider, key, :busy, table: table, ask: send_texts)
        expect(unchanged.size).to be > 1

        bodies, = posted(mod, provider, key, :busy, table: table, ask: send_texts) do |session|
          words.start!(session).confirm!(added, "PERSON")
        end
        expect(bodies.size).to eq(1)
      end
    end
  end

  providers.each do |mod, (provider, key)|
    %i[busy offline].each do |failure|
      # Mistral's helper sends again only when no answer came.
      next if mod == MistralHelper && failure == :busy

      { "with a table" => true, "without one" => false }.each do |chat, table|
        it "#{mod.name}, #{failure}, a chat #{chat}: is not sent" do
          unchanged, = posted(mod, provider, key, failure, table: table)
          expect(unchanged.size).to be > 1
          expect(unchanged).to all(include(added))

          bodies, shown = posted(mod, provider, key, failure, table: table) do |session|
            words.start!(session).confirm!(added, "PERSON")
          end
          expect(bodies.first).to include(added)
          expect(bodies.drop(1).join).not_to include(added)
          # The others make the request again, hidden, when no answer came.
          next unless failure == :busy || [MistralHelper, CohereHelper, OllamaHelper].include?(mod)

          expect(bodies.size).to eq(1)
          expect(shown.last["content"]).to include("it was not sent after that")
          expect(shown.map { |message| message["type"] }).to include("error")
        end
      end
    end
  end
end
