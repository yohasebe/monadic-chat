# frozen_string_literal: true

require "spec_helper"
require "rack"
require "rack/session/pool"
require "monadic/library"
require_relative "../../../../lib/monadic/utils/unlimited_session_store"
require_relative "../../../../lib/monadic/utils/websocket/library_handler"
require_relative "../../../../lib/monadic/utils/websocket/tts_handler"
require_relative "../../../../lib/monadic/agents/ai_user_agent"

# The session of a real chat is the object the app's session middleware
# (config.ru) makes, which is not a Hash: what reads a chat's words from it
# must not take only a Hash for a session.
RSpec.describe "A chat's words with the session a real chat has" do

  let(:pipeline) { double("Pipeline") }
  let(:words) { Monadic::Utils::Privacy::Words }

  after { words::LOCK.synchronize { words::TABLES.clear } }

  # The session object of a request through the same middleware as config.ru.
  def real_session(values)
    made = nil
    inner = lambda do |env|
      made = env["rack.session"]
      values.each { |k, v| made[k] = v }
      [200, {}, ["ok"]]
    end
    Rack::Session::CappedPool.new(inner, key: "monadic.session").call(Rack::MockRequest.env_for("/"))
    made
  end

  # A real session of a chat whose table holds the words.
  def hiding(values, hidden = [])
    session = real_session({ Monadic::Workspace::Chats::SESSION_KEY => Monadic::Workspace::Ids.generate(:chat) }.merge(values))
    words.start!(session).confirm_all!(hidden)
    session
  end

  # A real session of a chat with the mark whose table is not here.
  def table_lost(values = {})
    chat_id = Monadic::Workspace::Ids.generate(:chat)
    real_session({ parameters: { "app_name" => "ChatOpenAI" }, Monadic::Workspace::Chats::SESSION_KEY => chat_id,
                   words::MARK_KEY => chat_id }.merge(values))
  end

  it "is a session object that is not a Hash" do
    expect(real_session(_privacy_pipeline: pipeline)).not_to be_a(Hash)
  end

  it "keeps nothing of a chat with a word table in the Library" do
    replies = []
    host = Class.new { include WebSocketHelper }.new
    host.define_singleton_method(:send_to_client) { |_conn, payload| replies << payload }
    session = real_session(Monadic::Workspace::Chats::SESSION_KEY => "chat-1")
    Monadic::Utils::Privacy::Words.start!(session)
    expect(Monadic::Library::ConversationRecord).not_to receive(:of)
    expect(Monadic::Library::DeskImport).not_to receive(:start)
    host.send(:handle_ws_library_conversation_draft, nil, {}, session)
    host.send(:handle_ws_library_from_workbench, nil, { "item_id" => "i_1", "sha256" => "a" * 64 }, session)
    expect(replies.map { |r| [r["type"], r["error"]] })
      .to eq([%w[library_conversation_draft hides_words], %w[library_from_workbench hides_words]])
  end

  describe "when the words cannot be hidden, nothing is sent" do
    # The table is gone, and the empty stand-in given where the session was
    # not available.
    [["a chat whose table is lost", :table_lost], ["an empty stand-in session", :stand_in]].each do |label, kind|
      context "for #{label}" do
        let(:session) { kind == :stand_in ? {} : table_lost }

        it "puts no record of the chat on the work screen to keep in the Library" do
          expect(Monadic::Library::ConversationRecord).not_to receive(:of)
          expect { Monadic::Library::ConversationDraft.put(session, tab: "t", generation: 1, live: ->(_t) { 1 }) }
            .to raise_error(Monadic::Library::ConversationDraft::Refused)
        end
      end
    end

    it "tells a lost or unreadable session from a caller that acts for no chat" do
      outbound = Monadic::Utils::Privacy::Outbound
      expect { outbound.chat_session!(real_session(parameters: {})) }.not_to raise_error
      expect { outbound.chat_session!(outbound::NOT_FOR_A_CHAT) }.not_to raise_error # said by a caller not acting for a chat (MCP)
      # A session lost on the way (an argument not passed) is not taken for "not a chat".
      expect { outbound.chat_session!(nil) }.to raise_error(outbound::Refused, /not given/)
      # The stand-in given where the session was not available (another thread).
      expect { outbound.chat_session!({}) }.to raise_error(outbound::Refused, /could not be read/)
      expect { outbound.chat_session!("text") }.to raise_error(outbound::Refused)
    end

    it "keeps the session readable when it is copied for another thread (as the context extraction is)" do
      copy = real_session(parameters: {}).dup
      expect { Monadic::Utils::Privacy::Outbound.chat_session!(copy) }.not_to raise_error
    end
  end

  describe "AI User (a suggestion written by another model)" do
    let(:conversation) do
      [{ "role" => "user", "text" => "Email alice@example.com." }, { "role" => "assistant", "text" => "Done, alice@example.com." }]
    end
    def suggest(session)
      agent = Class.new { include AIUserAgent }.new
      sent = []
      app = double("app", send_query: nil)
      allow(app).to receive(:send_query) { |options, **| sent << options; "Thanks, I will write to <<EMAIL_ADDRESS_1>>." }
      allow(agent).to receive(:find_chat_app_for_provider).and_return(["ChatOpenAI", app])
      allow(agent).to receive(:default_model_for_provider).and_return("test-model")
      [agent.process_ai_user(session, { "ai_user_provider" => "openai" }), sent]
    end

    it "is asked with the conversation hidden, and the suggestion comes back with the word" do
      result, sent = suggest(hiding({ parameters: {}, messages: conversation }, [%w[alice@example.com EMAIL_ADDRESS]]))
      expect(sent.to_s).to include("<<EMAIL_ADDRESS_1>>")
      expect(sent.to_s).not_to include("alice@example.com")
      expect(result["content"]).to eq("Thanks, I will write to alice@example.com.")
    end

    it "is not asked when the words cannot be hidden" do
      result, sent = suggest(table_lost(messages: conversation))
      expect(sent).to be_empty
      expect(result["type"]).to eq("error")
    end

    it "is not asked when the chat's session cannot be read" do
      outbound = Monadic::Utils::Privacy::Outbound
      allow(outbound).to receive(:chat_session!).and_raise(outbound::Refused, "the chat's session could not be read")
      result, sent = suggest(real_session(parameters: {}, messages: conversation))
      expect(sent).to be_empty
      expect(result["type"]).to eq("error")
    end
  end
end
