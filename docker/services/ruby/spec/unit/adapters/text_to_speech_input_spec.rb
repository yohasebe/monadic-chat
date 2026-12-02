# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "json"
require_relative "../../../lib/monadic/adapters/text_to_speech_helper"

# The text to speak (and how to speak it) goes to the speech command on its
# stdin: no file of it is written in the shared folder, and it is never one
# of the command's arguments.
RSpec.describe "Text-to-speech input" do
  let(:helper) do
    Class.new do
      include MonadicHelper
      attr_reader :calls
      attr_accessor :outcome

      def send_command(command:, container:, stdin: nil, log: true, **_)
        (@calls ||= []) << { command: command, container: container, stdin: stdin, log: log }
        raise outcome if outcome.is_a?(Exception)

        outcome
      end
    end.new
  end

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = File.realpath(dir)
      example.run
    end
  end

  before do
    allow(Monadic::Utils::Environment).to receive(:shared_volume).and_return(@dir)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@dir)
    stub_const("CONFIG", {})
  end

  it "gives the command the text and the instructions on stdin, and writes no file" do
    helper.outcome = "speech.mp3"
    expect(helper.text_to_speech(text: "Thank you all", instructions: "slowly", out_dir: @dir)).to eq("speech.mp3")
    call = helper.calls.first
    expect(call[:container]).to eq("ruby")
    expect(JSON.parse(call[:stdin])).to eq("text" => "Thank you all", "instructions" => "slowly")
    expect(call[:command].join("\n")).not_to include("Thank you all", "slowly")
    expect(call[:command]).to include("--text-from-stdin", "--out-dir=#{@dir}")
    expect(call[:command].grep(/\A--name=\d+_\h{8}\z/).size).to eq(1)
    expect(call[:log]).to be(false)
    expect(Dir.children(@dir)).to be_empty
  end

  it "applies the speech dictionary to the text it sends" do
    stub_const("CONFIG", { "TTS_DICT" => { "AI" => "A.I." } })
    helper.outcome = "speech.mp3"
    helper.text_to_speech(text: "AI talk", out_dir: @dir)
    expect(JSON.parse(helper.calls.first[:stdin])["text"]).to eq("A.I. talk")
  end

  it "leaves nothing behind when the command raises" do
    helper.outcome = RuntimeError.new("stopped")
    expect { helper.text_to_speech(text: "Thank you all", out_dir: @dir) }.to raise_error(RuntimeError)
    expect(Dir.children(@dir)).to be_empty
  end

  it "makes nothing without a folder to put the speech in" do
    helper.outcome = "speech.mp3"
    expect(helper.text_to_speech(text: "Thank you all")).to start_with("Error occurred:")
    expect(helper.calls).to be_nil
    expect(Dir.children(@dir)).to be_empty
  end
end
