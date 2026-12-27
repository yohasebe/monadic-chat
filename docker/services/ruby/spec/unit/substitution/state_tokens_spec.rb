# frozen_string_literal: true

require_relative "../../spec_helper"
require "monadic/substitution/vocabulary"

# The session-state token ${NOTEBOOK} is not in DEFAULT_TOKENS: an app opts in
# via `vocabulary do; use :notebook; end`.
RSpec.describe "Monadic::Substitution::Vocabulary notebook token" do
  let(:described) { Monadic::Substitution::Vocabulary }

  describe "BUILTINS registry" do
    it "registers :notebook as ${NOTEBOOK} with :expand display" do
      meta = described::BUILTINS[:notebook]
      expect(meta[:token]).to eq("NOTEBOOK")
      expect(meta[:display]).to eq(:expand)
    end

    it "keeps the opt-in notebook token OUT of DEFAULT_TOKENS" do
      expect(described::DEFAULT_TOKENS).not_to include(:notebook)
    end
  end

  describe ".tokens_for (per-app applicability)" do
    it "excludes the opt-in token for an app that does not declare them" do
      tokens = described.tokens_for(nil)
      expect(tokens).not_to include(:notebook)
      expect(tokens).to include(:shared)
    end

    it "includes the notebook token when the app opts in via `use`" do
      settings = { vocabulary: { tokens: [:notebook], enabled: true } }
      expect(described.tokens_for(settings)).to include(:notebook)
    end
  end

  describe ".current_notebook" do
    it "reads notebook_filename from the monadic_state context slot" do
      session = {
        parameters: { "app_name" => "JupyterNotebookOpenAI" },
        monadic_state: {
          "JupyterNotebookOpenAI" => { context: { data: { "notebook_filename" => "analysis.ipynb" }, version: 2 } }
        }
      }
      expect(described.current_notebook(session)).to eq("analysis.ipynb")
    end

    it "returns nil when no notebook has been created" do
      expect(described.current_notebook({ parameters: { "app_name" => "JupyterNotebookOpenAI" } })).to be_nil
    end
  end

  describe "Registry invariants still hold with the renamed/added tokens" do
    it "passes validate_builtins! (UPPER_CASE, disjoint from Privacy <<TYPE_N>>)" do
      require "monadic/substitution/registry"
      expect { Monadic::Substitution::Registry.validate_builtins! }.not_to raise_error
    end
  end
end
