# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/workbench/orders"

# An order (a request that costs) is sent once: a second call for the same
# order joins the first, and one whose outcome was lost is not sent again in
# the same turn.
RSpec.describe Monadic::Workbench::Orders do
  let(:orders) { described_class }
  let(:outcome) { described_class::Outcome }
  let(:key) { orders.key(chat: "c", tool: "critique_music", sha256: "a" * 64, model: "m", focus: "") }

  before { orders.reset! }

  it "makes the same key for the same parts in any order, and another for any other part" do
    expect(orders.key(tool: "t", chat: "c")).to eq(orders.key(chat: "c", tool: "t"))
    expect(orders.key(chat: "c", tool: "t", focus: "x")).not_to eq(orders.key(chat: "c", tool: "t", focus: "y"))
  end

  it "sends once for two calls of the same order made together, and gives both the outcome" do
    sent = 0
    started = Queue.new
    release = Queue.new
    first = Thread.new do
      orders.place(key, turn: "r1") do
        sent += 1
        started << true
        release.pop
        outcome.new(:done, "critique")
      end
    end
    started.pop
    second = Thread.new { orders.place(key, turn: "r1") { sent += 1; outcome.new(:done, "another") } }
    deadline = Time.now + 5
    sleep 0.01 while second.alive? && second.status != "sleep" && Time.now < deadline
    release << true

    expect([first, second].map { |thread| thread.join(5)&.value&.value }).to eq(%w[critique critique])
    expect(sent).to eq(1)
  end

  it "does not send again in the same turn after an outcome was lost, and sends in a later turn" do
    sent = 0
    lost = orders.place(key, turn: "r1") { sent += 1; raise IOError, "the connection was reset" }
    expect(lost).to have_attributes(status: :unknown, value: "the connection was reset")

    again = orders.place(key, turn: "r1") { sent += 1; outcome.new(:done, "critique") }
    expect(again).to have_attributes(status: :unknown, value: nil)
    expect(sent).to eq(1)

    later = orders.place(key, turn: "r2") { sent += 1; outcome.new(:done, "critique") }
    expect(later).to have_attributes(status: :done, value: "critique")
    expect(sent).to eq(2)
    expect(orders.place(key, turn: "r1") { sent += 1; outcome.new(:done, "x") }.status).to eq(:done)
  end

  it "sends again after an order that was not sent or was refused" do
    sent = 0
    %i[not_sent refused].each do |status|
      expect(orders.place(key, turn: "r1") { sent += 1; outcome.new(status, "why") }.status).to eq(status)
    end
    expect(orders.place(key, turn: "r1") { sent += 1; outcome.new(:done, "critique") }).to be_done
    expect(sent).to eq(3)
  end

  it "counts a block that returns no outcome as lost" do
    expect(orders.place(key, turn: "r1") { "text" }).to be_unknown
  end

  it "keeps another order apart" do
    other = orders.key(chat: "c", tool: "critique_music", sha256: "b" * 64, model: "m", focus: "")
    orders.place(key, turn: "r1") { raise IOError, "lost" }
    expect(orders.place(other, turn: "r1") { outcome.new(:done, "critique") }).to be_done
  end

  it "forgets the oldest lost outcomes beyond what it keeps" do
    stub_const("#{described_class}::UNKNOWN_KEPT", 2)
    keys = %w[x y z].map { |name| orders.key(tool: name) }
    keys.each { |each_key| orders.place(each_key, turn: "r1") { raise IOError, "lost" } }

    expect(orders.place(keys[0], turn: "r1") { outcome.new(:done, "sent") }).to be_done
    expect(orders.place(keys[2], turn: "r1") { outcome.new(:done, "sent") }).to be_unknown
  end
end
