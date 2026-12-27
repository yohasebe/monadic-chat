# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/mdsl_source"
require_relative "../../../lib/monadic/utils/progressive_tool_manager"
require_relative "../../../lib/monadic/code_run_consent"
require_relative "../../../lib/monadic/workspace"

# Jupyter Notebook is Chat of the same provider that runs code from the
# start, where Chat asks first.
RSpec.describe "Jupyter Notebook, built on Chat" do
  apps = File.expand_path("../../../apps", __dir__)
  running = %w[make_notebook change_notebook run_code]

  after { Monadic::CodeRunConsent.clear! }

  Dir[File.join(apps, "jupyter_notebook", "*.mdsl")].each do |file|
    provider = File.basename(file, ".mdsl").delete_prefix("jupyter_notebook_")

    # The tools that run code, of those withheld in a chat the user allowed nothing in.
    def withheld(definition)
      state = MdslSource.load(definition)
      stub_const("APPS", { "SpecApp" => Struct.new(:settings).new(state.settings) })
      session = { parameters: { "app_name" => "SpecApp" }, messages: [], chat_id: Monadic::Workspace::Ids.generate(:chat) }
      Monadic::Utils::ProgressiveToolManager.withheld_tool_names(session, app: "SpecApp").to_a
    end

    it "runs code without asking with #{provider}, where Chat asks" do
      expect(withheld(file) & running).to eq([])
      expect(withheld(file.gsub("jupyter_notebook", "chat"))).to include(*running)
    end
  end
end
