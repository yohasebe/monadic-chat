# frozen_string_literal: true

require_relative "../../spec_helper"
require_relative "../../../lib/monadic/adapters/base_vendor_helper"
require_relative "../../../lib/monadic/utils/function_call_error_handler"
require_relative "../../../lib/monadic/utils/interaction_utils"

RSpec.describe ToolRun do
  let(:app_class) do
    Class.new do
      attr_reader :calls

      def initialize = @calls = []
      def settings = {}

      def plain(text: "x")
        @calls << [:plain, text]
        "said #{text}"
      end

      def with_session(text:, session:)
        @calls << [:with_session, text]
        { success: true, kept: session[:mark] }
      end

      def kept_unless_bad(text:)
        return { success: false, error: "not kept" } if text == "bad"

        @calls << [:kept_unless_bad, text]
        { success: true }
      end

      def pictured
        { success: true, _image: "model_view_1.png", gallery_html: "<p>g</p>", note: "n" }
      end

      def create_video(prompt:, session: nil)
        @calls << [:create_video, prompt]
        "made"
      end

      def broken
        raise ArgumentError, "it broke"
      end
    end
  end
  let(:app) { app_class.new }
  let(:session) { { parameters: { "app_name" => "Probe" }, mark: "m" } }
  let(:helper) do
    Class.new do
      include BaseVendorHelper
      include InteractionUtils
      include FunctionCallErrorHandler
    end.new
  end
  let(:error_text) { ->(e) { "ERROR: #{e.message}" } }

  before do
    stub_const("APPS", { "Probe" => app })
    allow(Monadic::Utils::ToolDispatchGuard).to receive(:refusal).and_return(nil)
  end

  def run(name, arguments = {}, **options)
    helper.run_tool_call("Probe", session, name, arguments, call_id: "c1", error_text: error_text, **options)
  end

  it "runs the tool with the arguments the model gave and returns what it returned" do
    result = run("plain", { text: "hello" })

    expect(app.calls).to eq([[:plain, "hello"]])
    expect(result).to have_attributes(name: "plain", value: "said hello", images: nil, stop: false)
  end

  it "settles what the reply made once the tool ran, whatever came of it" do
    Monadic::Workspace::RequestContext.with(Monadic::Workspace::RequestContext.new(chat_id: "c", request_id: "r")) do
      expect(Monadic::Workbench::Unfinished).to receive(:settle).with("r").twice
      run("plain")
      run("broken")
    end
  end

  it "notes that the reply read text from outside, when the tool gives such text, failed ones too" do
    outside = Monadic::History::OutsideText
    outside.clear!
    app.define_singleton_method(:run_code) { raise "stopped" }
    allow(outside).to receive(:current).and_return("req_1")
    run("plain")
    expect(outside.read?("req_1")).to be(false)
    run("run_code")
    expect(outside.read?("req_1")).to be(true)
  ensure
    outside.clear!
  end

  it "runs a tool without arguments" do
    expect(run("plain").value).to eq("said x")
  end

  it "gives the session to a tool that takes one, whatever the model wrote there, and leaves the given arguments as they were" do
    arguments = { text: "t", session: "from the model" }

    result = run("with_session", arguments)

    expect(result.value).to eq(success: true, kept: "m")
    expect(arguments).to eq(text: "t", session: "from the model")
  end

  it "does not run a tool the request did not offer" do
    allow(Monadic::Utils::ToolDispatchGuard).to receive(:refusal).and_return("❌ not offered")

    expect(run("plain").value).to eq("❌ not offered")
    expect(app.calls).to be_empty
  end

  it "does not run a tool the provider refuses" do
    result = run("plain", {}, refuse: -> { "❌ off" })

    expect(result.value).to eq("❌ off")
    expect(app.calls).to be_empty
  end

  it "runs the tool when the provider's own check has nothing against it" do
    expect(run("plain", {}, refuse: -> {}).value).to eq("said x")
  end

  it "answers request_tool without calling a method of the app" do
    allow(Monadic::Utils::ProgressiveToolManager).to receive(:handle_request_tool).and_return("unlocked")

    expect(run("request_tool", { name: "plain" }).value).to eq("unlocked")
    expect(Monadic::Utils::ProgressiveToolManager).to have_received(:handle_request_tool)
      .with(hash_including(app_name: "Probe", argument_hash: { name: "plain" }))
  end

  it "makes an exception the tool's result, by the provider's wording" do
    expect(run("broken").value).to eq("ERROR: it broke")
  end

  it "sets apart the images for the model and the HTML for the chat" do
    result = run("pictured")

    expect(result.images).to eq(["model_view_1.png"])
    expect(result.without_private_keys).to eq(success: true, gallery_html: "<p>g</p>", note: "n")
    expect(session[:tool_html_fragments]).to eq(["<p>g</p>"])
  end

  it "takes the reply's speech from the tool, with what the tool returned, and keeps the tool's result when that fails" do
    allow(Monadic::Utils::TtsTextExtractor).to receive(:extract_tts_text).and_raise("no speech")

    expect(run("plain").value).to eq("said x")
    expect(Monadic::Utils::TtsTextExtractor).to have_received(:extract_tts_text)
      .with(hash_including(function_name: "plain", function_return: "said x"))
  end

  it "marks the reply ended when the tool an app names for the reply's text succeeded" do
    allow(app).to receive(:settings).and_return({ tts_target: [:tool_param, "with_session", "text"] })

    run("with_session", { text: "the reply" })
    expect(session[:tts_text]).to eq("the reply")
    expect(session[:tts_reply_ended]).to be(true)
  end

  it "does not mark the reply ended when that tool failed, or for any other tool" do
    allow(app).to receive(:settings).and_return({ tts_target: [:tool_param, "broken", "text"] })

    run("broken", { text: "the reply" })
    run("plain", { text: "other" })
    expect(session[:tts_reply_ended]).to be_nil
  end

  context "with calls the model made in the same response as the tool that ends the reply" do
    before { allow(app).to receive(:settings).and_return({ tts_target: [:tool_param, "with_session", "text"] }) }

    it "does not run that tool a second time: the reply is said and kept once" do
      run("with_session", { text: "the reply" })
      second = run("with_session", { text: "another reply" })

      expect(app.calls).to eq([[:with_session, "the reply"]])
      expect(second).to have_attributes(name: "with_session", value: ToolRun::REPLY_ENDED, images: nil, stop: false)
      expect(session[:tts_text]).to eq("the reply")
    end

    it "does not run any other tool after it" do
      run("with_session", { text: "the reply" })

      expect(run("plain", { text: "later" }).value).to eq(ToolRun::REPLY_ENDED)
      expect(app.calls).to eq([[:with_session, "the reply"]])
    end

    it "runs the tools called before it, and runs it again after it failed" do
      allow(app).to receive(:settings).and_return({ tts_target: [:tool_param, "kept_unless_bad", "text"] })

      run("plain", { text: "first" })
      expect(run("kept_unless_bad", { text: "bad" }).value).to eq({ success: false, error: "not kept" })
      expect(run("kept_unless_bad", { text: "good" }).value).to eq({ success: true })
      expect(app.calls).to eq([[:plain, "first"], [:kept_unless_bad, "good"]])
      expect(session[:tts_text]).to eq("good")
    end

    it "runs tools again in the next response, once the reply's end was taken" do
      run("with_session", { text: "the reply" })
      Monadic::Utils::TtsTextExtractor.reply_ended(session)

      expect(run("plain", { text: "next" }).value).to eq("said next")
    end
  end

  it "says to stop once the same error has come back too often" do
    allow(helper).to receive(:handle_function_error).and_return(false, true)

    expect(run("broken").stop).to be(false)
    expect(run("broken").stop).to be(true)
  end

  describe "a tool whose call carries a sentence for the user" do
    let(:told) { [] }

    def call(name, arguments)
      helper.run_tool_call("Probe", session, name, arguments, call_id: "c1", error_text: error_text) { |f| told << f }
    end

    it "gives the sentence to the reply before the tool runs, and not to the tool" do
      allow(app).to receive(:create_video).and_wrap_original do |tool, **given|
        told << :ran
        tool.call(**given)
      end
      expect(call("create_video", { prompt: "a cat", say: " A cat, then. " }).value).to eq("made")
      expect(told).to eq([{ "type" => "tool_says", "content" => "A cat, then." }, :ran])
      expect(app.calls).to eq([[:create_video, "a cat"]])
    end

    it "says so without one too, and is silent for other tools" do
      call("create_video", { prompt: "a cat" })
      expect(told.map { |f| f["content"] }).to eq([""])
      told.clear
      call("plain", { text: "x" })
      expect(told).to eq([])
    end

    it "has the hidden words put back in the sentence, whose other tokens stay as written" do
      words = Monadic::Utils::Privacy::Words
      table = words.start!({ parameters: {}, monadic_chat_id: Monadic::Workspace::Ids.generate(:chat) })
      table.confirm!("Ada Lovelace", "PERSON")
      words.request do
        words.sent_with(table.snapshot)
        call("create_video", { prompt: "a cat", say: "For <<PERSON_1>>, in ${SHARED}/x." })
        nil
      end
      expect(told.map { |f| f["content"] }).to eq(["For Ada Lovelace, in ${SHARED}/x."])
    end

    it "is not told of when the tool is refused, and counts the same call as the same whatever the sentence" do
      allow(Monadic::Utils::ToolDispatchGuard).to receive(:refusal).and_return("no")
      call("create_video", { prompt: "a cat", say: "A cat." })
      expect(told).to eq([])
      allow(Monadic::Utils::ToolDispatchGuard).to receive(:refusal).and_return(nil)
      values = Array.new(ErrorPatternDetector::REPEAT_LIMIT) { |n| call("create_video", { prompt: "a cat", say: "Cat #{n}." }).value }
      expect(values.last).to include("was already called")
    end
  end

  describe "#read_arguments" do
    def read(json) = helper.send(:read_arguments, "plain", json)

    it "leaves out null only, and keeps a text as it is" do
      given = { "a" => nil, "b" => "null", "c" => "x = null", "d" => "", "e" => false, "f" => [nil], "g" => "“q”：{a}；" }
      expect(read(JSON.generate(given))).to eq(b: "null", c: "x = null", d: "", e: false, f: [nil], g: "“q”：{a}；")
    end

    it "takes blank text, null and what is not a set of arguments as none" do
      expect([nil, "", "  ", "null", "[]", "1"].map { |json| read(json) }).to all(eq({}))
    end

    it "does not read a text wherever it was cut off, nor one that is not JSON" do
      whole = JSON.generate("a" => { "b" => { "c" => "null”}，“d”：“e" } }, "f" => ["Example: {“g”} h"])
      expect((1...whole.length).map { |length| read(whole[0, length]) }).to all(be_nil)
      expect(["{“a”: 1}", "not JSON"].map { |json| read(json) }).to all(be_nil)
    end
  end

  describe "#call_sent_back" do
    it "holds an empty object in place of arguments that do not read as JSON" do
      call = ->(json) { { "id" => "c1", "function" => { "name" => "plain", "arguments" => json } } }
      sent = ['{"text":"a', "", nil, '{ "text": "a" }', { "text" => "a" }].map { |json| helper.send(:call_sent_back, call.(json)) }
      expect(sent).to eq(["{}", "{}", "{}", '{ "text": "a" }', { "text" => "a" }].map(&call))
    end
  end
end
