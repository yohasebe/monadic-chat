# frozen_string_literal: true

require_relative "../../spec_helper"

# Invariant contract for the session-state vocabulary tokens.
#
# The ${NOTEBOOK} resolver in vocabulary.rb reads what the Jupyter tools
# write: a rename on either side would make it quietly stop resolving.
RSpec.describe "session-state token key contract" do
  # The notebook the Jupyter tools used last is what ${NOTEBOOK} reads:
  # asked of the resolver itself, after a tool made one.
  it "resolves ${NOTEBOOK} to the notebook a Jupyter tool made" do
    require_relative "../../../lib/monadic/shared_tools/jupyter_operations"
    require_relative "../../../lib/monadic/shared_tools/monadic_session_state"
    require_relative "../../../lib/monadic/substitution/vocabulary"
    app = Class.new do
      include MonadicSharedTools::JupyterOperations
      include Monadic::SharedTools::MonadicSessionState
    end.new
    chat = Monadic::Workspace::Ids.generate(:chat)
    session = { Monadic::Workspace::Chats::SESSION_KEY => chat, parameters: { "app_name" => "JupyterNotebookOpenAI" } }
    allow(Monadic::Workspace::Notebooks).to receive(:create).and_return("conversations/x_w/work/analysis.ipynb")
    Monadic::TurnState.reset!
    reply = Monadic::Workbench::Caller.new(chat_id: chat, epoch: Monadic::Workspace::Chats.epoch(chat),
                                           request_id: Monadic::Workspace::Ids.generate(:request), session: session)
    allow(Monadic::Workbench::Caller).to receive(:current).and_return(reply)

    app.create_jupyter_notebook(filename: "analysis", session: session)
    expect(Monadic::Substitution::Vocabulary.current_notebook(session)).to eq("conversations/x_w/work/analysis.ipynb")
  end
end
