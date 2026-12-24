# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../lib/monadic/behaviors"
require_relative "../../lib/monadic/workspace/request_context"
require_relative "../../lib/monadic/utils/progressive_tool_manager"
require_relative "../../lib/monadic/utils/system_prompt_injector"

# A behavior: the way of working an app fixes for its chats, or a message
# names in a chat of an app that offers it. Its instructions and the tools they call follow from the one
# value.
RSpec.describe Monadic::Behaviors do
  let(:taint) { Monadic::Utils::Privacy::Taint }
  let(:apps) do
    { "Offers" => double(settings: { behaviors: ["iteration"] }),
      "All" => double(settings: { behaviors: described_class::KNOWN }),
      "Plain" => double(settings: {}),
      "Fixed" => double(settings: { "behavior" => "accumulation" }) }
  end
  let(:document_tools) do
    MonadicSharedTools::Registry::TOOL_GROUPS.fetch(:documents)[:tools].map { |tool| tool[:name].to_s }
  end

  before { stub_const("APPS", apps) }

  def session(app, behavior = nil)
    { parameters: { "app_name" => app, "behavior" => behavior }.compact }
  end

  describe ".named" do
    it "is a known behavior's name, and nil for anything else" do
      expect(described_class.named("iteration")).to eq("iteration")
      expect(described_class.named("drafts")).to be_nil
      expect(described_class.named("")).to be_nil
      expect(described_class.named(nil)).to be_nil
    end
  end

  describe ".offered" do
    it "is what the app's behaviors feature names" do
      expect(described_class.offered("Offers")).to eq(["iteration"])
      expect(described_class.offered("Plain")).to eq([])
      expect(described_class.offered("No such app")).to eq([])
      expect(described_class.offered(nil)).to eq([])
    end

    it "leaves out a name that is not a behavior" do
      stub_const("APPS", { "Odd" => double(settings: { behaviors: %w[iteration other] }) })
      expect(described_class.offered("Odd")).to eq(["iteration"])
    end
  end

  describe ".chosen" do
    it "is the behavior the message names, in an app that offers it" do
      expect(described_class.chosen(session("Offers", "iteration"))).to eq("iteration")
    end

    it "is none where the message names none, or one that is not a behavior" do
      expect(described_class.chosen(session("Offers"))).to be_nil
      expect(described_class.chosen(session("Offers", ""))).to be_nil
      expect(described_class.chosen(session("Offers", "other"))).to be_nil
    end

    it "is none in an app that does not offer it" do
      expect(described_class.chosen(session("Plain", "iteration"))).to be_nil
    end

    it "is the one the app always works by, whatever the message names" do
      [nil, "", "iteration", "other"].each do |named|
        expect(described_class.chosen(session("Fixed", named))).to eq("accumulation")
      end
    end

    it "is none in a chat without a work screen, also in an app that always works by one" do
      chat = session("Fixed")
      allow(taint).to receive(:allows?).with(chat, :work_screen).and_return(false)
      expect(described_class.chosen(chat)).to be_nil
    end

    it "is none in a chat that has no work screen" do
      chat = session("Offers", "iteration")
      allow(taint).to receive(:allows?).with(chat, :work_screen).and_return(false)
      expect(described_class.chosen(chat)).to be_nil
    end

    it "is the one of the message being answered, not the one the chat's parameters hold by then" do
      chat = session("Offers", "iteration")
      none = Monadic::TurnSettings.of("behavior" => "")
      context = Monadic::Workspace::RequestContext.new(chat_id: "c", settings: none, parameters: chat[:parameters])
      Monadic::Workspace::RequestContext.with(context) do
        expect(described_class.chosen(chat)).to be_nil
      end

      later = session("Offers")
      named = Monadic::TurnSettings.of("behavior" => "iteration")
      context = Monadic::Workspace::RequestContext.new(chat_id: "c", settings: named, parameters: later[:parameters])
      Monadic::Workspace::RequestContext.with(context) do
        expect(described_class.chosen(later)).to eq("iteration")
      end
    end
  end

  describe "a message, when the chat's app changes while it is answered" do
    def answering(message, chat)
      settings = Monadic::TurnSettings.accepted(message, chat[:parameters])
      chat[:parameters].merge!(message)
      context = Monadic::Workspace::RequestContext.new(chat_id: "c", settings: settings, parameters: chat[:parameters])
      Monadic::Workspace::RequestContext.with(context) { yield }
    end

    it "keeps to none in an app without a behavior" do
      chat = session("Offers")
      answering({ "app_name" => "Offers", "behavior" => "" }, chat) do
        chat[:parameters]["app_name"] = "Fixed"
        expect(described_class.chosen(chat)).to be_nil
        expect(described_class.closed_tool_names(chat, "Offers").to_a).to match_array(document_tools)
      end
    end

    it "keeps to the behavior of the app it was sent to" do
      chat = session("Fixed")
      answering({ "app_name" => "Fixed", "behavior" => "iteration" }, chat) do
        chat[:parameters]["app_name"] = "Plain"
        expect(described_class.chosen(chat)).to eq("accumulation")
        expect(described_class.closed_tool_names(chat, "Fixed")).to be_empty
      end
    end

    it "works as the app it names does, not the one the chat had" do
      chat = session("Fixed")
      answering({ "app_name" => "Plain", "behavior" => "iteration" }, chat) do
        expect(described_class.chosen(chat)).to be_nil
      end
    end
  end

  describe ".closed_tool_names" do
    it "closes the behavior's tools while the message does not choose it" do
      expect(described_class.closed_tool_names(session("Offers")).to_a).to match_array(document_tools)
      expect(described_class.closed_tool_names(session("Offers", "other")).to_a).to match_array(document_tools)
    end

    it "closes none while the message chooses it" do
      expect(described_class.closed_tool_names(session("Offers", "iteration"))).to be_empty
    end

    it "closes none in an app that offers no behavior" do
      expect(described_class.closed_tool_names(session("Plain"))).to be_empty
    end

    it "closes none in an app that always works by a behavior, until its chat has no work screen" do
      chat = session("Fixed")
      expect(described_class.closed_tool_names(chat)).to be_empty
      allow(taint).to receive(:allows?).and_call_original
      allow(taint).to receive(:allows?).with(chat, :work_screen).and_return(false)
      expect(described_class.closed_tool_names(chat).to_a).to match_array(document_tools)
    end

    it "closes none of the tools the chosen behavior shares with the others" do
      described_class::KNOWN.each do |name|
        expect(described_class.closed_tool_names(session("All", name))).to be_empty
      end
      expect(described_class.closed_tool_names(session("All")).to_a).to match_array(document_tools)
    end

    it "goes by the app given rather than the chat's" do
      expect(described_class.closed_tool_names(session("Plain"), "Offers").to_a).to match_array(document_tools)
    end

    it "closes them in a chat that has no work screen, whatever the message names" do
      chat = session("Offers", "iteration")
      allow(taint).to receive(:allows?).and_call_original
      allow(taint).to receive(:allows?).with(chat, :work_screen).and_return(false)
      expect(described_class.closed_tool_names(chat).to_a).to match_array(document_tools)
    end
  end

  describe "the tool list" do
    let(:manager) { Monadic::Utils::ProgressiveToolManager }

    it "leaves the behavior's tools out until the message chooses it" do
      expect(manager.closed_tool_names(session("Offers"))).to include(*document_tools)
      expect(manager.closed_tool_names(session("Offers", "iteration"))).not_to include(*document_tools)
    end

    it "leaves them in for an app that always works by the behavior" do
      expect(manager.closed_tool_names(session("Fixed"))).not_to include(*document_tools)
    end
  end

  describe "the instructions" do
    let(:injector) { Monadic::Utils::SystemPromptInjector }

    def said(chat)
      injector.build_injections(session: chat, options: {}).find { |given| given[:name] == :work_screen }&.dig(:content)
    end

    it "are those of the behavior the message is answered with" do
      expect(said(session("Offers", "iteration"))).to eq(injector::WORK_SCREEN_PROMPTS["iteration"])
      expect(said(session("Fixed", "iteration"))).to eq(injector::WORK_SCREEN_PROMPTS["accumulation"])
      expect(said(session("Offers"))).to be_nil
      expect(said(session("Plain", "iteration"))).to be_nil
    end

    it "are each behavior's own, and name a tool the same message is offered" do
      texts = described_class::KNOWN.map do |name|
        chat = session("All", name)
        expect(Monadic::Utils::ProgressiveToolManager.closed_tool_names(chat)).not_to include("write_section")
        said(chat)
      end
      expect(texts).to all(include("write_section"))
      expect(texts.uniq.size).to eq(texts.size)
    end
  end

  it "has a tool group and instructions for every behavior" do
    described_class::KNOWN.each do |name|
      expect(MonadicSharedTools::Registry::TOOL_GROUPS).to have_key(described_class::TOOL_GROUPS.fetch(name))
    end
    expect(Monadic::Utils::SystemPromptInjector::WORK_SCREEN_PROMPTS.keys).to match_array(described_class::KNOWN)
  end
end
