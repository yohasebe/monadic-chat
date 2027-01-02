# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/monadic/utils/spoken_trace'
require_relative '../../../lib/monadic/utils/websocket'
require_relative '../../support/app_probe'

RSpec.describe Monadic::Utils::SpokenTrace do
  rate = 16_000
  # A tone of the given loudness (0.0 to 1.0) and length, as the page sends it.
  sound = lambda do |loud, seconds|
    [Array.new((rate * seconds).round) { |i| (Math.sin(i * 0.2) * loud * 32_767).round }.pack('s<*')].pack('m0')
  end
  let(:trace) { described_class.for(user_speech_display: 'waveform', sts_input_rate: rate) }

  it 'is made only for an app that shows the wave' do
    expect(described_class.for({})).to be_nil
    expect(described_class.for(nil)).to be_nil
    expect(described_class.for('user_speech_display' => 'text')).to be_nil
    expect(described_class.for('user_speech_display' => 'waveform')).to be_a(described_class)
  end

  it 'gives the length of the voice without the quiet around it, and higher bars where it was louder' do
    [[0, 1], [0.05, 1], [0.5, 1], [0, 1]].each { |loud, seconds| trace.hear(sound.call(loud, seconds)) }
    spoken = trace.take
    expect(spoken['seconds']).to eq(2.0)
    expect(spoken['levels'].length).to eq(20)
    expect(spoken['levels'].first).to be < spoken['levels'].last
    expect(spoken['levels']).to all(be_between(described_class::VOICE, described_class::TOP))
  end

  it 'keeps a pause within an utterance, and leaves out a noise long before it' do
    [[0.5, 0.1], [0, 4], [0.5, 1], [0, 1], [0.5, 1]].each { |loud, seconds| trace.hear(sound.call(loud, seconds)) }
    expect(trace.take['seconds']).to eq(3.0)
  end

  it 'measures the same however the sound is cut into pieces' do
    whole = sound.call(0.5, 1).unpack1('m')
    trace.hear([whole].pack('m0'))
    at_once = trace.take
    whole.scan(/.{1,334}/mn) { |piece| trace.hear([piece].pack('m0')) }
    expect(trace.take).to eq(at_once)
  end

  it 'has no levels where nothing was loud enough, and begins anew after each utterance' do
    trace.hear(sound.call(0.5, 1))
    trace.take
    trace.hear(sound.call(0, 1))
    expect(trace.take).to eq('levels' => [], 'seconds' => 0)
  end

  it 'draws a long utterance in a bounded number of bars' do
    trace.hear(sound.call(0.5, 30))
    expect(trace.take).to include('levels' => Array.new(described_class::BARS, 9), 'seconds' => 30.0)
  end

  it 'joins two utterances of one message' do
    joined = described_class.join({ 'levels' => [1] * 30, 'seconds' => 3 }, { 'levels' => [9] * 30, 'seconds' => 2.5 })
    expect(joined['seconds']).to eq(5.5)
    expect(joined['levels'].length).to eq(described_class::BARS)
    expect(joined['levels'].minmax).to eq([1, 9])
    expect(described_class.join(nil, { 'levels' => [2], 'seconds' => 1 })).to eq('levels' => [2], 'seconds' => 1)
    expect(described_class.join(nil, nil)).to be_nil
  end

  it 'takes a kept trace only in its own form' do
    good = { 'levels' => [0, 9], 'seconds' => 1.25 }
    expect(described_class.clean(good.merge('more' => '<b>'))).to eq('levels' => [0, 9], 'seconds' => 1.3)
    [nil, [], good.merge('levels' => ['9']), good.merge('levels' => [10]), good.merge('levels' => [1] * 41),
     good.merge('seconds' => '1'), good.merge('seconds' => -1)].each { |bad| expect(described_class.clean(bad)).to be_nil }
  end

  describe 'on a user message' do
    include AppProbe

    spoken = { 'levels' => [3, 9], 'seconds' => 1.0 }

    it 'comes back from an exported chat in its own form alone, and not on a reply' do
      out, = run_app_probe(<<~'RUBY')
        require "rack"
        require "rack/mock_request"
        require "json"
        app, = Rack::Builder.parse_file("config.ru")
        taken = nil
        WebSocketHelper.singleton_class.prepend(Module.new { define_method(:stage_import) { |_tab, imported| taken = imported; "t" } })
        spoken = { "levels" => [3, 9], "seconds" => 1.0, "more" => "x" }
        said = [["user", spoken], ["assistant", spoken], ["user", spoken.merge("levels" => ["9"])]]
        file = { "parameters" => { "app_name" => "ChatOpenAI" },
                 "messages" => said.map { |role, trace| { "role" => role, "text" => "Hallo", "spoken" => trace } } }
        body = "--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"chat.json\"\r\n" \
               "Content-Type: application/json\r\n\r\n#{file.to_json}\r\n--B--\r\n"
        answer = Rack::MockRequest.new(app).post("http://localhost:4567/load?tab_id=probe-tab", input: body,
                                                 "CONTENT_TYPE" => "multipart/form-data; boundary=B", "HTTP_HOST" => "localhost:4567")
        puts "PROBE #{{ "status" => answer.status, "spoken" => taken && taken[:messages].map { |m| m["spoken"] } }.to_json}"
      RUBY
      expect(out).to eq('status' => 200, 'spoken' => [spoken, nil, nil])
    end

    it 'is kept by the history and by a shared export in its own form alone, and not on a reply' do
      host = Class.new { include WebSocketHelper }.new
      { 'user' => spoken, 'assistant' => nil }.each do |role, kept|
        message = { 'mid' => 'm', 'role' => role, 'text' => 'Hallo', 'spoken' => spoken.merge('more' => 'x') }
        expect(Monadic::History::Serializer.message(message)['spoken']).to eq(kept)
        expect(host.send(:privacy_clean_messages, [message]).first['spoken']).to eq(kept)
      end
    end
  end
end
