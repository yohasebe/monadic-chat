# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../lib/monadic/behaviors"
require_relative "../../lib/monadic/workspace/request_context"
require_relative "../../lib/monadic/utils/progressive_tool_manager"
require_relative "../../lib/monadic/utils/system_prompt_injector"

# A behavior: the way of working a message names, in a chat of an app that
# offers it. Its instructions and the tools they call follow from the one
# value.
RSpec.describe Monadic::Behaviors do
  let(:taint) { Monadic::Utils::Privacy::Taint }
  let(:apps) do
    { "Offers" => double(settings: { behaviors: ["iteration"] }),
      "All" => double(settings: { behaviors: described_class::KNOWN }),
      "Plain" => double(settings: {}),
      "Drafts" => double(settings: { work_screen: "drafts" }) }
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
      expect(described_class.chosen(session("Drafts", "iteration"))).to be_nil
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
      expect(described_class.closed_tool_names(session("Drafts"))).to be_empty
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

    it "leaves them in for an app that works on the work screen in every chat" do
      expect(manager.closed_tool_names(session("Drafts"))).not_to include(*document_tools)
    end
  end

  describe "the instructions" do
    let(:injector) { Monadic::Utils::SystemPromptInjector }

    it "are those of the behavior's work screen mode while the message chooses it" do
      expect(injector.work_screen_mode(session("Offers", "iteration"))).to eq("drafts")
      expect(injector.work_screen_mode(session("Offers"))).to be_nil
      expect(injector.work_screen_mode(session("Plain", "iteration"))).to be_nil
    end

    it "stay the app's own where it names a work screen mode" do
      expect(injector.work_screen_mode(session("Drafts"))).to eq("drafts")
    end

    it "are each behavior's own" do
      modes = described_class::KNOWN.map { |name| injector.work_screen_mode(session("All", name)) }
      expect(modes).to eq(%w[drafts parts goal])
    end

    it "name a tool the same message is offered" do
      described_class::KNOWN.each do |name|
        chat = session("All", name)
        mode = injector.work_screen_mode(chat)
        expect(injector::WORK_SCREEN_PROMPTS.fetch(mode)).to include("write_section")
        expect(Monadic::Utils::ProgressiveToolManager.closed_tool_names(chat)).not_to include("write_section")
      end
    end
  end

  it "has a tool group and a work screen mode for every behavior" do
    described_class::KNOWN.each do |name|
      expect(MonadicSharedTools::Registry::TOOL_GROUPS).to have_key(described_class::TOOL_GROUPS.fetch(name))
      expect(Monadic::Utils::SystemPromptInjector::WORK_SCREEN_PROMPTS).to have_key(described_class::WORK_SCREEN_MODES.fetch(name))
    end
  end
end
