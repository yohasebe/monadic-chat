# frozen_string_literal: true

require "spec_helper"
require_relative "../../../../lib/monadic/utils/websocket"

RSpec.describe Monadic::Workspace::TurnRange do
  def card(mid, role, **fields)
    { "mid" => mid, "role" => role, "app_name" => "Chat", "text" => mid }.merge(fields.transform_keys(&:to_s))
  end

  let(:user) { card("u", "user", request_id: "one") }
  let(:answer) { card("a", "assistant", reply_to: "one", workbench_installed: true) }
  let(:last) { card("z", "user") }
  let(:cards) { [user, answer, last] }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:rack) { { messages: cards, parameters: { "app_name" => "Chat" }, chat_id: chat, _ws_generation: 1,
                 Monadic::ChatOrigin::VERDICT => true } }
  let(:socket) { Class.new { include WebSocketHelper }.new }
  let(:sent) { [] }

  def request(mid = "a", **fields)
    { "mid" => mid, "message" => "DELETE_PLAN", "request" => "r" }.merge(fields.transform_keys(&:to_s))
  end

  def dispatch(obj, **state)
    socket.handle_delete_message(nil, obj, **state)
    sent.last
  end

  def apply(mid = "a", scope = "below", action: "delete")
    plan = dispatch(request(mid))
    request(mid, message: "DELETE_APPLY", action: action, scope: scope, plan: plan.fetch("plan"))
  end

  before do
    stub_const("APPS", %w[Chat Else Other].to_h { |name| [name, double(settings: {})] })
    Thread.current[:rack_session] = rack
    Thread.current[:websocket_session_id] = "tab"
    allow(WebSocketHelper).to receive(:while_live).with("tab", 1, chat).and_yield
    allow(socket).to receive(:history_taken_elsewhere?).and_return(false)
    allow(socket).to receive(:send_to_client) { |_, data| sent << data }
    allow(socket).to receive(:send_or_broadcast) { |json, _| sent << JSON.parse(json) }
    allow(socket).to receive(:sync_session_state!)
    allow(socket).to receive(:check_past_messages).and_return({})
    allow(Monadic::TurnState::Notes).to receive(:refresh)
    allow(Monadic::Workbench::Channel).to receive(:changed)
  end

  after do
    Thread.current[:rack_session] = Thread.current[:websocket_session_id] = nil
    Monadic::Workbench::Terminal.forget(chat)
  end

  it "has the application in the browser follow a deletion that moved or put back files, and no other" do
    expect(Monadic::WorkScreen::AppVersions).to receive(:follow).once.with(rack, tab: "tab", generation: 1)
    allow(socket).to receive(:trash_made_files).and_return([])
    dispatch(apply("z"))
    allow(socket).to receive(:trash_made_files).and_return(["conversations/x/auto_forge/Timer"])
    allow(socket).to receive(:rebuild_documents)
    dispatch(apply("a"))
  end

  it "numbers visible prompts and all replies of the same request on the page only" do
    cards.unshift(card("system", "system"), card("old", "user", reply_stopped: true),
                  card("other", "user", app_name: "Else"), card("search", "user", type: "search"))
    cards.insert(-2, card("more", "assistant", reply_to: "one"), card("orphan", "assistant", reply_to: "two"))
    shown = described_class.visible(cards, "Chat")
    expect(described_class.visible([card("gone", "user", app_name: "Gone"), card("on", "user", app_name: "Gone", continued_in: "Chat")], "Chat").map { |m| m["mid"] }).to eq(["on"])
    expected = { "old" => 1, "u" => 2, "a" => 2, "more" => 2, "orphan" => 3, "z" => 4 }
    expect(described_class.numbers(shown)).to eq(expected)
    expect(described_class.number_for(rack, last)).to eq(4)
    expect(cards.to_json).not_to include("turn_number")
  end

  it "keeps terminal records off past_messages without changing the saved reply" do
    answer["workbench_runs"] = [{ "output" => "private" }]
    page = described_class.history(cards)
    expect(page["type"]).to eq("past_messages")
    expect(page["content"]).to include(answer.except("workbench_runs", "workbench_installed"))
    expect(page.to_json).not_to include("workbench_runs", "private")
    expect(answer["workbench_runs"]).to eq([{ "output" => "private" }])
  end

  it "sends the same positions on import and reconnect, even without message IDs" do
    cards.unshift(card("sys", "system"), card("other", "user", app_name: "Else"), card(nil, "user"))
    allow(socket).to receive(:prepare_apps_data).and_return({})
    allow(socket).to receive(:sleep)
    socket.send(:send_chat_to_page, nil, rack)
    socket.send(:push_apps_data, nil, {}, socket.send(:prepare_filtered_messages))
    pages = sent.select { |frame| frame["type"] == "past_messages" }
    expect(pages.map { |page| page["turn_numbers"] }).to eq([[nil, 1, 2, 2, 3]] * 2)
    expect(pages.first["content"]).to eq(pages.last["content"])
    expect(pages.first["content"].to_json).not_to include("turn_number")
  end

  it "gives the numbers of the messages that remain" do
    cards.replace([user, card("extra", "user"), card("legacy", "assistant"), last, card("tail", "assistant")])
    expect(dispatch(apply("z", "turn"))["turn_numbers"]).to eq("u" => 1, "extra" => 2, "legacy" => 2)
    expect(dispatch(apply("legacy", "turn"))["turn_numbers"]).to eq("u" => 1)
    expect(dispatch(apply("u", "message"))["turn_numbers"]).to eq({})
  end

  it "offers the complete suffix from either side without terminal content" do
    answer["workbench_runs"] = [{ "output" => "private" }]
    %w[u a].each do |mid|
      data = dispatch(request(mid))
      expect(data["options"]).to eq([{ action: "erase", scope: "message", from: mid, installed: mid == "a", mids: [mid] },
                                     { action: "erase", scope: "turn", from: "u", installed: true, mids: %w[u a] },
                                     { action: "delete", scope: "below", count: 3, from: "u", installed: true, drawn: false,
                                       own: %w[u z], prompt: "u" }])
      expect(data["restricted"]).to be(true)
      expect(data.to_json).not_to include("private", "workbench_")
      answer["workbench_runs"].clear
      expect(dispatch(request(mid))["plan"]).to eq(data["plan"])
    end
  end

  it "partitions orphan replies, Live openings, legacy pairs and consecutive prompts" do
    orphan = card("b", "assistant", reply_to: "missing")
    legacy = card("c", "assistant")
    opening = card("d", "assistant")
    expect(described_class.turns([opening, user, answer, orphan, last, legacy])).to eq(
      [[opening], [user, answer], [orphan], [last, legacy]]
    )
    expect(described_class.turns([last, user, legacy])).to eq([[last], [user, legacy]])
  end

  it "keeps terminal choices and skips system, search and other apps" do
    hidden = [card("s", "system"), card("x", "user", type: "search"), card("y", "user", app_name: "Other")]
    cards.replace([user, *hidden, answer])
    expect(dispatch(request("s"))["options"].map { |o| o.values_at(:action, :scope) }).to eq([%w[erase message]])
    expect(dispatch(request("u"))["options"].map { |o| o[:installed] }).to eq([false, true, true])
    expect(dispatch(apply("a"))["mids"]).to eq(%w[u s a])
    expect(cards).to eq(hidden.drop(1))
  end

  it "includes multiple attempts and drawings below an ordinary message" do
    cards.unshift(card("first", "user"))
    cards << card("b", "assistant", workbench_installed: true, workbench_drawn: [{}])
    expect(dispatch(request("first"))["options"].last).to include(installed: true, drawn: true, count: 5)
    expect(socket).not_to receive(:take_off_drawn)
    expect(dispatch(apply("first").merge("keep_drawn" => true))["mids"]).to eq(%w[first u a z b])
    expect(socket).to have_received(:sync_session_state!).once
  end

  it "preserves history and files on a changed plan even when the endpoints match" do
    cards.insert(2, card("b", "user"))
    expect(socket).not_to receive(:trash_made_files)
    expect(socket).not_to receive(:sync_session_state!)
    [-> { cards.delete_at(2) }, -> { cards.insert(2, card("c", "assistant")) },
     -> { answer["reply_to"] = "other" }, -> { answer.delete("workbench_installed") },
     -> { cards << card("tail", "user") }, -> { rack[:chat_id] = "another" }].each do |change|
      obj = apply
      change.call
      before = cards.to_json
      allow(WebSocketHelper).to receive(:while_live).and_yield
      expect(dispatch(obj)).to include("ok" => false, "reason" => "changed")
      expect(cards.to_json).to eq(before)
    end
  end

  { %w[erase message] => %w[u], %w[erase turn] => %w[u a], %w[delete below] => %w[u a z] }.each do |(action, scope), chosen|
    it "keeps a provider greeting without an id: #{action} #{scope}" do
      greeting = { "role" => "user", "text" => "Hi, there!" }
      cards.unshift(greeting)
      answer.delete("workbench_installed")
      socket.handle_edit_message(nil, request("a", message: "EDIT", content: "Updated"))
      expect(answer["text"]).to eq("Updated")
      expect(dispatch(apply("u", scope, action: action)).then { |data| data["mids"] || data["erased"].map { |m| m["mid"] } }).to eq(chosen)
      expect(cards.first).to equal(greeting)
      expect(greeting["text"]).to eq("Hi, there!")
      expect(cards.drop(1).map { |m| m["mid"] }).to eq(action == "erase" ? %w[u a z] : [])
    end
  end

  it "removes only the tail and never expands an unknown id to the entire chat" do
    obj = apply("z", "message")
    expect(dispatch(obj.merge("mid" => "missing"))["ok"]).to be(false)
    expect(cards.map { |m| m["mid"] }).to eq(%w[u a z])
    expect(dispatch(obj)["mids"]).to eq(["z"])
    expect(cards).to eq([user, answer])
  end

  it "rejects invalid visible ids and collisions with hidden messages" do
    obj = apply
    [nil, "", " ", "a"].each do |id|
      cards << card(id, "user")
      expect(dispatch(obj)["ok"]).to be(false)
      expect(dispatch(request)["ok"]).to be(false)
      expect(cards.size).to eq(4)
      cards.pop
    end
    cards << card("a", "user", app_name: "Other")
    expect(dispatch(request)["ok"]).to be(false)
    expect(dispatch(obj)["ok"]).to be(false)
    expect(cards.size).to eq(4)
  end

  it "does the history lookup and planning outside the connection lock and rejects a changed list" do
    locked = false
    allow(socket).to receive(:history_taken_elsewhere?) { expect(locked).to be(false); false }
    allow(described_class).to receive(:plan).and_wrap_original do |original, *args|
      expect(locked).to be(false)
      original.call(*args)
    end
    obj = apply
    allow(WebSocketHelper).to receive(:while_live) do |*_, &block|
      cards << card("next", "user")
      locked = true
      block.call
    ensure
      locked = false
    end
    expect(dispatch(obj)["reason"]).to eq("changed")
    expect(cards.size).to eq(4)
  end

  it "refuses a forged scope and legacy deletes of both protected cards" do
    %w[a u].each do |mid|
      expect(dispatch(apply(mid, "message"))["reason"]).to eq("refused")
      expect(dispatch(request(mid, message: "DELETE"))["type"]).to eq("delete_refused")
    end
    expect(cards.size).to eq(3)
  end

  it "deletes only the last card for a request without a plan" do
    answer.delete("workbench_installed")
    expect(dispatch(request("u", message: "DELETE", scope: "below", action: "erase"))["type"]).to eq("delete_refused")
    dispatch(request("z", message: "DELETE", scope: "below"))
    expect(cards.map { |card| card["mid"] }).to eq(%w[u a])
    expect(user["text"]).to eq("u")
  end

  it "refuses a stale generation or a chat taken elsewhere" do
    obj = apply
    allow(socket).to receive(:history_taken_elsewhere?).and_return(true)
    expect(dispatch(obj)["reason"]).to eq("refused")
    allow(socket).to receive(:history_taken_elsewhere?).and_return(false)
    allow(WebSocketHelper).to receive(:while_live).and_return(false)
    expect(dispatch(obj)["reason"]).to eq("refused")
    expect(cards.size).to eq(3)
  end

  it "blocks generation, stopping, pending HTML, saving and Live without stopping it" do
    obj = apply
    expect(dispatch(obj, queue: Queue.new << {})["reason"]).to eq("busy")
    expect(dispatch(obj, thread: { reply_handle: double(busy?: true) })["reason"]).to eq("busy")
    handle, = WebSocketHelper::Replies.open(request_id: "saving", chat_id: chat, tab: "tab", generation: 1)
    begin
      handle.attach(Thread.current)
      handle.begin!
      expect(dispatch(obj)["reason"]).to eq("busy")
      handle.answer! { nil }
      expect(dispatch(obj)["reason"]).to eq("busy")
      handle.take_for_saving
      expect(dispatch(obj)["reason"]).to eq("busy")
    ensure
      handle.end!
    end
    rack[:_sts] = {}
    expect(dispatch(obj)["reason"]).to eq("busy")
    expect(rack[:_sts]).to eq({})
    expect(cards.size).to eq(3)
  end

  it "cleans up newest first once and does not reapply a confirmed range" do
    obj = apply
    cards.reverse_each { |m| expect(socket).to receive(:trash_made_files).with(rack, m, []).ordered.and_return(["path"]) }
    expect(socket).to receive(:rebuild_documents).once
    expect(socket).to receive(:release_sent_images).once
    expect(dispatch(obj)["mids"]).to eq(%w[u a z])
    expect(dispatch(obj)["ok"]).to be(false)
    expect(cards).to be_empty
  end

  it "keeps a stopped prompt protected through editing and a new answer" do
    user.merge!("workbench_installed" => true, "reply_stopped" => true)
    cards.delete(answer)
    socket.handle_edit_message(nil, request("u", message: "EDIT", content: "new"))
    expect(user).to include("text" => "new", "workbench_installed" => true)
    expect(dispatch(request("u"))["options"]).to eq([{ action: "erase", scope: "message", from: "u", installed: true, mids: ["u"] },
                                                     { action: "delete", scope: "below", count: 2, from: "u", installed: true,
                                                       drawn: false, own: %w[u z], prompt: "u" }])
    expect(dispatch(apply("u", "message"))["ok"]).to be(false)
    cards.insert(1, card("new", "assistant", reply_to: "one"))
    expect(dispatch(request("new"))["options"].last.values_at(:action, :scope)).to eq(%w[delete below])
    expect(dispatch(apply("new"))["mids"]).to eq(%w[u new z])
    expect(cards).to be_empty
  end

  it "takes the wave of what was said off a message that is typed over" do
    user["spoken"] = { "levels" => [4], "seconds" => 1.0 }
    socket.handle_edit_message(nil, request("u", message: "EDIT", content: user["text"]))
    expect(user).to have_key("spoken")
    socket.handle_edit_message(nil, request("u", message: "EDIT", content: "new"))
    expect(user).to include("text" => "new")
    expect(user).not_to have_key("spoken")
  end

  it "protects the reply before changing text or images and allows editing its prompt" do
    edit = request("a", message: "EDIT", content: "new", images: ["new"])
    socket.handle_edit_message(nil, edit)
    expect(sent.last).to include("edit_refused" => true, "not_accepted" => true)
    expect(answer["text"]).to eq("a")
    expect(answer).not_to have_key("images")
    socket.handle_edit_message(nil, edit.merge("mid" => "u"))
    expect(user["text"]).to eq("new")
    cards.pop
    answer["workbench_runs"] = [{}]
    socket.handle_edit_message(nil, edit)
    expect(answer).to include("text" => "new", "workbench_installed" => true)
    expect(answer).not_to have_key("workbench_runs")
    cards << last
    expect(dispatch(request)["restricted"]).to be(true)
  end

  describe "a range to the end" do
    let(:answer) { card("a", "assistant", reply_to: "one") }

    def scopes(mid)
      dispatch(request(mid))["options"].select { |o| o[:action] == "delete" }.to_h { |o| [o[:scope], o] }
    end

    it "is the same from the prompt and from its reply, and starts with the prompt" do
      ranges = %w[u a].map { |mid| scopes(mid)["below"] }
      expect(ranges.uniq).to eq([{ action: "delete", scope: "below", count: 3, from: "u", installed: false, drawn: false,
                                   own: %w[u z], prompt: "u" }])
      expect(dispatch(apply("a"))["mids"]).to eq(%w[u a z])
    end

    it "is offered once, and gives a message back only from the start of a turn to the end" do
      expect(scopes("a").keys).to eq(["below"])
      expect(scopes("z").transform_values { |o| o[:prompt] }).to eq("message" => "z")
      cards.pop
      expect(scopes("a").transform_values { |o| o[:prompt] }).to eq("turn" => "u")
    end

    it "takes the system messages added on the way, and not the one the chat began with" do
      cards.replace([card("s", "system"), user, answer, card("note", "system"), last])
      expect(dispatch(apply("a"))["mids"]).to eq(%w[u a note z])
      expect(cards.map { |m| m["mid"] }).to eq(["s"])
    end

    it "gives nothing back where the assistant spoke first or the message has no words" do
      cards.replace([card("hello", "assistant"), last])
      expect(scopes("hello")["below"]).not_to have_key(:prompt)
      last["text"] = " "
      expect(scopes("z")["message"]).not_to have_key(:prompt)
    end

    it "refuses a plan made when the choices covered other messages" do
      obj = apply("a")
      shown = described_class.plan(rack, "a")
      allow(described_class).to receive(:turns).and_return([[user], [answer], [last]])
      expect(described_class.plan(rack, "a")[:plan]).not_to eq(shown[:plan])
      expect(dispatch(obj)["reason"]).to eq("changed")
      expect(cards.size).to eq(3)
    end
  end

  describe "removing the text" do
    let(:answer) do
      card("a", "assistant", reply_to: "one", thinking: "secret", html: "<p>secret</p>", edited_at: "2026-01-01",
                             second_opinion: { "state" => "offered" }, workbench_runs: [{ "seq" => 1, "input" => "secret", "output" => "secret" }],
                             workbench_made: ["m"], state_changes: ["c"], a_later_field: "secret")
    end
    let(:erased) { Monadic::Workspace::ErasedText::TEXT }

    it "leaves the card, its place and what it changed, and nothing that was said" do
      expect(socket).not_to receive(:trash_made_files)
      data = dispatch(apply("a", "turn", action: "erase"))
      expect(data["ok"]).to be(true)
      expect(data["erased"]).to eq([user, answer])
      expect(data).not_to include("mids", "turn_numbers", "unsaved")
      expect(answer).to eq("mid" => "a", "role" => "assistant", "app_name" => "Chat", "reply_to" => "one",
                           "workbench_made" => ["m"], "state_changes" => ["c"], "text" => erased, "text_erased" => true)
      expect(user).to include("text" => erased, "request_id" => "one")
      expect(last["text"]).to eq("z")
      expect(socket).to have_received(:sync_session_state!).twice
    end

    it "offers what is left to remove, and still the end of the chat" do
      dispatch(apply("u", "message", action: "erase"))
      options = dispatch(request("u"))["options"]
      expect(options.map { |o| o.values_at(:action, :scope, :from) }).to eq([%w[erase turn a], %w[delete below u]])
      expect(options.first).to include(rest: true, mids: ["a"])
      expect(options.last).to include(own: ["z"])
      expect(options.last).not_to have_key(:prompt)
      expect(dispatch(request("a"))["options"].map { |o| o.values_at(:action, :scope) }).to eq([%w[erase message], %w[delete below]])
      dispatch(apply("a", "message", action: "erase"))
      expect(dispatch(request("a"))["options"].map { |o| o[:action] }).to eq(["delete"])
      expect(dispatch(apply("a"))["mids"]).to eq(%w[u a z])
    end

    it "is offered in a turn that tried an installation, and keeps its mark" do
      answer["workbench_installed"] = true
      dispatch(apply("a", "message", action: "erase"))
      expect(answer).to include("workbench_installed" => true, "text_erased" => true)
      expect(dispatch(request("a"))["restricted"]).to be(true)
    end

    it "tells an erased message by its mark, not by its words" do
      user["text"] = erased
      expect(dispatch(request("u"))["options"].first).to include(action: "erase", scope: "message")
    end

    it "does not edit an erased message" do
      dispatch(apply("u", "message", action: "erase"))
      socket.handle_edit_message(nil, request("u", message: "EDIT", content: "new"))
      expect(user["text"]).to eq(erased)
    end

    it "is refused for the app's own prompt" do
      cards.unshift(card("s", "system"))
      expect(dispatch(request("s"))["options"].to_a).to be_empty
    end

    it "waits for a message being suggested from the chat" do
      expect(dispatch(apply("a", "message", action: "erase"), suggestion: double(alive?: true))["reason"]).to eq("busy")
      expect(answer["text"]).to eq("a")
    end

    it "is not done from a plan made before the text was removed, nor when a message is taken back" do
      obj = apply("a", "message", action: "erase")
      expect(dispatch(obj.merge("withdraw" => true))["ok"]).to be(false)
      expect(dispatch(obj)["ok"]).to be(true)
      expect(dispatch(obj)["reason"]).to eq("changed")
    end

    it "removes the pictures no other message shows, and keeps the others" do
      allow(Monadic::Workbench::Picture).to receive(:references_of) do |m|
        { "a" => [{ "id" => "own" }, { "id" => "shared" }], "z" => [{ "id" => "shared" }] }.fetch(m["mid"], [])
          .reject { m["text_erased"] }
      end
      expect(Monadic::Workbench::Picture).to receive(:remove).with(chat, "own").once
      dispatch(apply("a", "message", action: "erase"))
    end

    it "says when the saved chat still has the text, and only then" do
      store = instance_double(Monadic::History::Store, owner: nil)
      allow(Monadic::History).to receive(:enabled?).and_return(true)
      allow(Monadic::History::Store).to receive(:default).and_return(store)
      allow(store).to receive(:get).with(chat).and_return({ "payload" => { "messages" => [{ "mid" => "a", "text" => "a" }] } })
      expect(dispatch(apply("a", "message", action: "erase"))).to include("ok" => true, "unsaved" => true)
      allow(store).to receive(:get).with(chat).and_return({ "payload" => { "messages" => [Monadic::Workspace::ErasedText.of(user)] } })
      expect(dispatch(apply("u", "message", action: "erase"))).not_to have_key("unsaved")
    end

    it "is not told as done when a newer connection took the tab with the text, and touches nothing it shares" do
      expect(Monadic::Workbench::Picture).not_to receive(:remove)
      expect(Monadic::Workbench::Terminal).not_to receive(:changed!)
      expect(Monadic::CodeRunConsent).not_to receive(:decline)
      expect(socket).not_to receive(:release_sent_images)
      allow(Monadic::Workbench::Picture).to receive(:references_of).and_return([{ "id" => "own" }])
      allow(socket).to receive(:sync_session_state!).and_return(:stale)
      data = dispatch(apply("a", "message", action: "erase"))
      expect(data).to include("ok" => false, "reason" => "refused")
      expect(data).not_to have_key("erased")
    end

    it "hands a newer connection no run that was added while the text was removed" do
      tab = SecureRandom.hex(10)
      answer["workbench_installed"] = true
      cards[1] = Monadic::Workspace::ErasedText.of(answer).merge("workbench_runs" => [{ "output" => "secret" }])
      expect(WebSocketHelper.save_tab_state(tab, rack, {})).to be(true)
      handed = WebSocketHelper.fetch_session_state(tab)[:messages]
      expect(handed[1]).to eq(Monadic::Workspace::ErasedText.of(answer))
      expect(handed[1]).to include("workbench_installed" => true)
      expect(handed.values_at(0, 2)).to eq([user, last])
    end

    it "leaves the images sent to a newer connection that took the tab meanwhile" do
      goes = []
      allow(Monadic::Workbench::Sent).to receive(:release) { |*, &block| goes << block.call }
      dispatch(apply("a", "message", action: "erase"))
      allow(socket).to receive(:sync_session_state!) do
        allow(WebSocketHelper).to receive(:while_live).and_return(false)
        nil
      end
      expect(dispatch(apply("u", "message", action: "erase"))["ok"]).to be(true)
      expect(goes).to eq([true, false])
    end

    it "takes the notes' lock before the connections', as the notes keeper does" do
      free = nil
      allow(WebSocketHelper).to receive(:while_live) do |*, &block|
        free = WebSocketHelper::NOTES_APPLY_LOCK.owned? if free.nil?
        block.call
      end
      dispatch(apply("a", "message", action: "erase"))
      expect(free).to be(true)
    end

    it "drops the summary Grok made of the chat" do
      rack[:grok_compaction] = { "blob" => "secret" }
      dispatch(apply("a", "message", action: "erase"))
      expect(rack).not_to have_key(:grok_compaction)
    end

    it "ends every offer that waits for the user" do
      [Monadic::SecondOpinion, Monadic::BrowserPress, Monadic::CodeRunConsent, Monadic::HistoryConsent].each do |offers|
        expect(offers).to receive(:decline).once
      end
      dispatch(apply("a", "message", action: "erase"))
    end
  end

  describe "taking back a message that failed to send" do
    let(:last) { card("z", "user", request_id: "two") }

    def withdraw(**fields)
      dispatch(request("z", withdraw: true, request_id: "two", **fields))
    end

    it "takes only the last message, still as it was sent" do
      plan = withdraw
      expect(plan["ok"]).to be(true)
      expect(withdraw(request_id: "one")["reason"]).to eq("changed")
      expect(withdraw(request_id: nil)["reason"]).to eq("changed")
      apply = { message: "DELETE_APPLY", action: "delete", scope: "message", plan: plan["plan"] }
      last["reply_stopped"] = true
      expect(withdraw(**apply)["reason"]).to eq("changed")
      last.delete("reply_stopped")
      last["edited_at"] = "2026-01-01T00:00:00Z"
      expect(withdraw(**apply)["reason"]).to eq("changed")
      last.delete("edited_at")
      expect(withdraw(**apply)["mids"]).to eq(["z"])
    end

    it "leaves a message that was answered" do
      cards << card("b", "assistant", reply_to: "two")
      expect(withdraw["reason"]).to eq("changed")
    end

    it "leaves a message that a system message follows" do
      cards << card("note", "system")
      expect(withdraw["reason"]).to eq("changed")
    end
  end

  describe "changing a message's text" do
    let(:answer) { card("a", "assistant", reply_to: "one") }

    def edit(mid, text)
      socket.handle_edit_message(nil, request(mid, message: "EDIT", content: text))
      sent.reverse.find { |data| data["type"] == "edit_success" || data["edit_refused"] }
    end

    it "keeps when it was changed and nothing made from the earlier text" do
      answer.merge!("original_text" => "earlier", "tokens" => 9, "html" => "earlier", "thinking" => "earlier",
                    "second_opinion" => { "state" => "done" }, "second_opinion_result" => { "text" => "earlier" }, "state_changes" => [{ "x" => 1 }])
      data = edit("a", "later")
      expect(data["edited_at"]).to eq(answer["edited_at"])
      expect(Time.iso8601(answer["edited_at"])).to be_within(60).of(Time.now)
      expect(answer).to include("text" => "later", "state_changes" => [{ "x" => 1 }], "reply_to" => "one")
      expect(answer.keys & WebSocketHelper::MADE_FROM_TEXT).to be_empty
      expect(rack.to_json).not_to include("earlier")
    end

    it "withdraws a second opinion offered on the earlier text" do
      expect(Monadic::SecondOpinion).to receive(:decline).with(rack).once
      edit("u", "u")
      edit("u", "later")
    end

    it "drops the runs of a reply only when its text changes" do
      expect(Monadic::Workbench::Terminal).to receive(:changed!).with(rack, edited: answer).once
      edit("a", "a")
      edit("a", "later")
    end

    it "does not mark a text saved as it was, and takes no empty text" do
      expect(edit("a", "a")).not_to have_key("edited_at")
      expect(answer).not_to have_key("edited_at")
      [" \n", "", nil, 5, ["b"], { "b" => 1 }].each { |text| expect(edit("a", text)["reason"]).to eq("blank") }
      expect(answer["text"]).to eq("a")
    end

    it "is kept in the history and in a file for others, in its checked form" do
      edit("u", "later")
      expect(Monadic::History::Serializer.message(user)).to include("text" => "later", "edited_at" => user["edited_at"])
      expect(socket.send(:privacy_clean_messages, [user]).first["edited_at"]).to eq(user["edited_at"])
      user["edited_at"] = "<b>now</b>"
      expect(Monadic::History::Serializer.message(user)).not_to have_key("edited_at")
      expect(socket.send(:privacy_clean_messages, [user]).first).not_to have_key("edited_at")
    end
  end

  describe "what the chat agreed on" do
    let(:user) { card("u", "user", request_id: "one", text: "From now on, be brief.") }
    let(:answer) { card("a", "assistant", reply_to: "one", ground_changes: [wish("c1", user)]) }
    let(:last) { card("z", "user", request_id: "two", text: "From now on, be thorough.") }
    let(:reply) { card("y", "assistant", reply_to: "two", ground_changes: [wish("c2", last, "replaces" => "c1")]) }
    let(:cards) { [user, answer, last, reply] }

    def wish(cid, message, more = {})
      { "op" => "put", "cid" => cid, "id" => cid, "slot" => "item",
        "ref" => Monadic::CommonGround.locate(message, message["text"]).first }.merge(more)
    end

    def agreed
      Monadic::CommonGround.active(cards).map(&:text)
    end

    it "is told before a deletion brings earlier words back" do
      options = dispatch(request("z"))["options"].to_h { |o| [[o[:action], o[:scope]], o[:revived]] }
      expect(options).to include(["delete", "turn"] => ["From now on, be brief."], ["erase", "message"] => nil)
      dispatch(apply("z", "turn"))
      expect(agreed).to eq(["From now on, be brief."])
    end

    it "asks again when it changed while the dialog was open" do
      asked = apply("z", "turn")
      Monadic::CommonGround.add!(cards.last, Monadic::CommonGround.answer(cards, "undo", "c2"))
      expect(dispatch(asked)).to include("ok" => false, "reason" => "changed")
    end

    it "goes with the text it was read in, and stays without the text of the reply" do
      dispatch(apply("y", "message", action: "erase"))
      expect(agreed).to eq(["From now on, be thorough."])
      dispatch(apply("z", "message", action: "erase"))
      expect(agreed).to eq([])
      expect(cards.to_json).not_to include("thorough")
      expect(reply["ground_changes"][0]["ref"].keys).to contain_exactly("mid", "whole")
    end

    it "is not on the cards the page is given" do
      last["text_rev"] = "r1"
      page = described_class
      given = [page.history(cards), page.html(rack, reply), page.page(cards)]
      expect(given.to_json).not_to match(/ground_changes|text_rev/)
      expect(reply).to have_key("ground_changes")
    end

    it "waits once its message is edited" do
      allow(socket).to receive(:update_message_status_after_edit)
      socket.handle_edit_message(nil, { "mid" => "z", "content" => "From now on, be thorough. Not really." })
      expect(Monadic::CommonGround.state(cards)[:entries].map(&:status)).to eq(["edited"])
    end
  end
end
