# frozen_string_literal: true

require "spec_helper"
require_relative "../../../../lib/monadic/utils/websocket"

RSpec.describe "A message to the page in the detail log" do
  it "is its type and its length" do
    message = JSON.generate({ "type" => "stt_partial", "content" => "Hello Ada" })
    expect(WebSocketHelper.notice_for_log(message)).to eq("type=stt_partial #{message.length} characters")
  end

  it "has no type when the message names none in a word" do
    expect(WebSocketHelper.notice_for_log('{"type":"Hello Ada"}')).to eq("type= 20 characters")
    expect(WebSocketHelper.notice_for_log("Hello Ada")).to eq("type= 9 characters")
  end
end
