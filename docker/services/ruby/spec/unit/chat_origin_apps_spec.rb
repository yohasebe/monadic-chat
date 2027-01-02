# frozen_string_literal: true

require "spec_helper"
require_relative "../support/app_probe"

# The apps as they are loaded: where the chats of each, and of each that was
# merged or removed, go on.
RSpec.describe "The app a chat goes on in, with the apps loaded" do
  include AppProbe

  let(:script) do
    <<~'RUBY'
      require "rack"
      require "json"
      Rack::Builder.parse_file("config.ru")
      origin = Monadic::ChatOrigin
      names = Monadic::Utils::AppNames
      moved = APPS.keys.reject { |name| origin.goes_on_in(name) == name }
      removed = names::RENAMED.reject { |old, now| origin.goes_on_in(old) == now }.keys
      gone = %w[openai anthropic gemini xai mistral deepseek cohere meta ollama].to_h { |key| [key, origin.goes_on_in("Gone", record: { "provider" => key })] }
      session = { parameters: { "app_name" => "GoneMistral", "model" => "none" }, chat_id: "c",
                  messages: [{ "role" => "user", "text" => "hi", "app_name" => "GoneMistral" }] }
      origin.settle!(session, from: :history)
      chat = APPS["ChatMistral"].settings
      puts "PROBE " + JSON.generate("moved" => moved, "removed" => removed, "gone" => gone,
                                    "model" => session[:parameters]["model"] == chat["model"] && !chat["model"].to_s.empty?,
                                    "prompt" => session[:messages].first["text"] == chat["initial_prompt"] && !chat["initial_prompt"].to_s.empty?)
    RUBY
  end

  it "is its own, that of the same provider, or none" do
    result, = run_app_probe(script)
    expect(result).to eq("moved" => [], "removed" => ["SecondOpinionPerplexity"], "model" => true, "prompt" => true,
                         "gone" => { "openai" => "ChatOpenAI", "anthropic" => "ChatClaude", "gemini" => "ChatGemini", "xai" => "ChatGrok",
                                     "mistral" => "ChatMistral", "deepseek" => "ChatDeepSeek", "cohere" => "ChatCohere",
                                     "meta" => "ChatMeta", "ollama" => "ChatOllama" })
  end
end
