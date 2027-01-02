# frozen_string_literal: true

require "spec_helper"
require "monadic/chat_origin"

# The app a chat taken back goes on in.
RSpec.describe Monadic::ChatOrigin do
  before do
    apps = { "ChatOpenAI" => "openai", "ChatClaude" => "anthropic", "ChatOllama" => "ollama", "ChatMistral" => "mistral",
             "ChatterOfMine" => "xai", "MathTutorOpenAI" => "openai", "MyLocal" => "ollama" }
    stub_const("APPS", apps.transform_values { |provider| double(settings: { provider: provider }) })
    allow(MonadicDSL::BuiltInApps).to receive(:include?) { |name| !%w[ChatterOfMine MyLocal].include?(name) }
  end

  def goes_on(name, record = {}, said = []) = described_class.goes_on_in(name, record: record, said: said)

  it "keeps a chat in its app while that is there" do
    expect(goes_on("MathTutorOpenAI", {}, %w[MathTutorOpenAI ChatOpenAI])).to eq("MathTutorOpenAI")
    expect(goes_on("MyLocal", { "group" => "For study" })).to eq("MyLocal")
    expect(goes_on("MyLocal", { "group" => "For study", "provider" => "ollama" })).to eq("MyLocal")
    expect(goes_on("ChatPlusOpenAI")).to eq("ChatOpenAI")
  end

  it "goes on in the Chat of the same provider when the app is gone" do
    expect(goes_on("GoneOpenAI")).to eq("ChatOpenAI")
    expect(goes_on("GoneMistralAI")).to eq("ChatMistral")
    expect(goes_on("Gone", { "provider" => "ollama" })).to eq("ChatOllama")
    expect(goes_on("Gone", { "group" => "Anthropic" }, ["Gone", "GoneClaude", nil])).to eq("ChatClaude")
  end

  it "takes an app of the same name but another provider as another app" do
    expect(goes_on("ChatOpenAI", { "provider" => "ollama" })).to eq("ChatOllama")
    expect(goes_on("MyLocal", { "provider" => "openai", "group" => "Ollama" })).to eq("ChatOpenAI")
  end

  it "only shows a chat whose provider is not known or has no Chat here" do
    expect([goes_on("Gone"), goes_on("Gone", { "group" => "For study" }), goes_on(""), goes_on(nil)]).to all(be_nil)
    expect(goes_on("SecondOpinionPerplexity")).to be_nil
    expect(goes_on("GonePerplexity")).to be_nil
    expect(goes_on("GoneGrok")).to be_nil
  end

  it "only shows a chat that names an app of another provider, or of one not known" do
    expect(goes_on("MathTutorOpenAI", {}, %w[MathTutorOpenAI ChatClaude])).to be_nil
    expect(goes_on("MathTutorOpenAI", {}, %w[MathTutorOpenAI Another])).to be_nil
    expect(goes_on("ChatOpenAI", { "app" => "ChatOllama", "continued" => ["ChatOpenAI"] })).to be_nil
    expect(goes_on("ChatOpenAI", { "app" => "Gone", "provider" => "openai", "continued" => %w[ChatOllama ChatOpenAI] })).to be_nil
    expect(goes_on("GoneOpenAI", {}, %w[GoneOpenAI ChatOpenAI])).to eq("ChatOpenAI")
    expect(goes_on("GoneOpenAI", {}, %w[GoneOpenAI ChatOllama])).to be_nil
    expect(goes_on("GoneOpenAI", {}, %w[GoneOpenAI Another])).to be_nil
  end

  it "only shows a chat whose record does not say which provider it was with" do
    expect(goes_on("ChatOpenAI", { "group" => "Ollama" })).to be_nil
    expect(goes_on("ChatOpenAI", { "provider" => "somewhere" })).to be_nil
  end

  it "takes the chat of a removed app as that of one that is gone" do
    expect(goes_on("SecondOpinionOpenAI", {}, ["SecondOpinionOpenAI"])).to eq("ChatOpenAI")
    expect(goes_on("SecondOpinionOpenAI", { "group" => "Anthropic" })).to be_nil
    expect(Monadic::Utils::AppNames.merged("SecondOpinionOpenAI")).to eq("SecondOpinionOpenAI")
    expect(Monadic::Utils::AppNames.merged("ChatPlusOpenAI")).to eq("ChatOpenAI")
  end

  it "only shows a chat kept without its provider where an app of another one has the name of a removed app" do
    stub_const("APPS", APPS.merge("SecondOpinionOllama" => double(settings: { provider: "openai" })))
    allow(MonadicDSL::BuiltInApps).to receive(:include?) { |name| name.start_with?("Chat") }
    expect(goes_on("SecondOpinionOllama")).to be_nil
    expect(goes_on("ChatOllama", {}, ["SecondOpinionOllama"])).to be_nil
    expect(goes_on("ChatOpenAI", {}, ["SecondOpinionOllama"])).to be_nil
    expect(goes_on("SecondOpinionOllama", { "provider" => "openai" })).to eq("SecondOpinionOllama")
  end

  it "knows the provider of a removed app whatever app has the name of the Chat it is listed under" do
    allow(MonadicDSL::BuiltInApps).to receive(:include?) { |name| name == "ChatOpenAI" }
    { "ChatOllama" => "openai", "SecondOpinionOllama" => "openai" }.each do |name, provider|
      stub_const("APPS", { "ChatOpenAI" => "openai", name => provider }.transform_values { |key| double(settings: { provider: key }) })
      expect(goes_on("SecondOpinionOllama")).to be_nil, name
    end
  end

  it "takes no name that is not a provider's as OpenAI" do
    config = MonadicDSL::ProviderConfig
    expect(["OpenAI", "Claude", "deep seek", "MistralAI", "Ollama-Local", "For study", "", nil].map { |name| config.key_for(name) })
      .to eq(["openai", "anthropic", "deepseek", "mistral", "ollama", nil, nil, nil])
  end
end
