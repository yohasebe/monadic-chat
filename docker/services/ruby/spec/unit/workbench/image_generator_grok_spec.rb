# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require "shellwords"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/channel"
require_relative "../../../lib/monadic/shared_tools/image_creation"
require_relative "../../../lib/monadic/utils/tts_text_extractor"

RSpec.describe "the Grok image tool on the workbench" do
  def png(width, height, salt = "")
    "\x89PNG\r\n\x1A\n".b + [13].pack("N") + "IHDR".b + [width, height].pack("NN") + "\x08\x02\x00\x00\x00".b +
      "\x00" * 4 + salt.b
  end

  let(:root) { Dir.mktmpdir }
  let(:shared) { File.join(root, "data").tap { |d| Dir.mkdir(d) } }
  let(:store) { Monadic::Workbench::Store.new(File.join(root, "state", "workbench").tap { |d| FileUtils.mkdir_p(File.dirname(d)) }) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) do
    { chat_id: chat, _ws_generation: 1, parameters: { "app_name" => "ImageGeneratorGrok" },
      messages: [{ "mid" => "m-user", "role" => "user", "text" => "a cat" }] }
  end
  let(:request) { Monadic::Workspace::RequestContext.new(chat_id: chat) }
  let(:app) { Class.new(MonadicApp) { include MonadicSharedTools::ImageCreation::XaiTools }.new }
  let(:commands) { [] }
  let(:seen_inputs) { [] }

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Approvals.reset!
    Monadic::Workbench::Offer.reset!
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(shared)
    allow(Monadic::Utils::Environment).to receive(:shared_volume).and_return(shared)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(File.join(root, "state"))
  end

  after do
    Monadic::Workspace::Ledger.clear_unsettled!
    FileUtils.rm_rf(root)
  end

  # A generator that reads the inputs the server gave it and writes what it
  # is given into the out folder named in its command, as the script does.
  def fake_generator(bytes: png(64, 48), name: "grok_image_1.png")
    allow(app).to receive(:send_command) do |command:, **, &block|
      commands << ArgvOptions.words(command)
      commands.last.each_cons(2) do |flag, value|
        seen_inputs << Monadic::Workbench::JobOutput.read_input(value) if flag == "--job-input"
      end
      out_dir = commands.last[commands.last.index("--out-dir") + 1]
      Monadic::Workbench::JobOutput.write!(out_dir, name, bytes) if bytes
      said = bytes ? '{"success": true}' : '{"success": false, "error": "refused"}'
      block ? block.call(said, "", nil) : said
    end
  end

  def in_reply
    key = Monadic::Workspace::ChatScope::KEY
    saved = Fiber[key]
    Fiber[key] = Monadic::Workspace::ChatScope::Scope.of(session)
    Monadic::Workspace::RequestContext.with(request) { yield }
  ensure
    Fiber[key] = saved
  end

  def generate(**extra)
    in_reply do
      tool = extra.key?(:item) ? :edit_image : :create_image
      args = { prompt: "a cat", session: session }.merge(extra)
      Monadic::Workbench::Caller.inject!(args, app.method(tool), session)
      app.public_send(tool, **args)
    end
  end

  def job_inputs(command)
    command.each_cons(2).select { |flag, _| flag == "--job-input" }.map(&:last)
  end

  it "places one image in the chat's folder and puts it on the workbench" do
    fake_generator
    result = generate
    expect(result).to be_a(Monadic::Workbench::Offered)
    expect(commands.last).to include("--out-dir")
    expect(result.path).to match(%r{\Aconversations/.+/artifacts/\d{8}-\d{6}_grok_image_1\.png\z})
    expect(File.binread(File.join(shared, result.path))).to eq(png(64, 48))
    expect(Dir.children(shared)).to eq(["conversations"])
    expect(Dir.children(File.join(store.chat_dir(chat), "jobs"))).to be_empty
  end

  it "says in the reply when the generator used another model than the one asked for" do
    allow(app).to receive(:send_command) do |command:, **, &block|
      args = ArgvOptions.words(command)
      Monadic::Workbench::JobOutput.write!(args[args.index("--out-dir") + 1], "grok_image_1.png", png(64, 48))
      block.call(JSON.generate(success: true, fallback_from: "big", message: "Requested model big was unavailable."), "", nil)
    end
    result = generate
    expect(Monadic::Workbench::Offer.reply_text(result)).to start_with("Requested model big was unavailable.")
    expect(JSON.parse(result.to_s)["notice"]).to eq("Requested model big was unavailable.")
    fake_generator
    expect(JSON.parse(generate.to_s)).not_to have_key("notice")
    expect(Monadic::Workbench::ImageTool.notice_in('{"fallback_from": "big", "message": {"x": 1}}')).to be_nil
    expect(Monadic::Workbench::ImageTool.notice_in(JSON.generate(fallback_from: "big", message: "a" * 1000)).size)
      .to eq(Monadic::Workbench::ImageTool::NOTICE_LIMIT)
  end

  it "refuses without the reply's chat before running anything" do
    fake_generator
    expect(app.create_image(prompt: "a cat", session: session)).to start_with("❌")
    expect(commands).to be_empty
  end

  it "edits the item named, given through the run's input folder" do
    fake_generator(bytes: png(64, 48, "first"), name: "first.png")
    first = generate
    fake_generator(bytes: png(64, 48, "second"), name: "second.png")
    second = generate(item: first.item_id, prompt: "make it brighter")
    expect(job_inputs(commands.last).size).to eq(1)
    expect(seen_inputs.last).to eq(png(64, 48, "first"))
    board = Monadic::Workbench::Board.for(chat, store: store)
    expect(board.item(second.item_id).dig("artifact", "derived_from")).to eq(board.item(first.item_id).dig("artifact", "id"))
    expect(Dir.children(shared)).to eq(["conversations"])
  end

  it "gives the generator's error back when it made nothing" do
    fake_generator(bytes: png(64, 48, "first"), name: "first.png")
    first = generate
    fake_generator(bytes: nil)
    expect(generate(item: first.item_id)).to include("refused")
    expect(Monadic::Workbench::Board.for(chat, store: store).snapshot[:items].size).to eq(1)
  end

  describe "the reply" do
    let(:host) do
      Class.new(MonadicApp) { include GrokHelper }.new.tap do |h|
        allow(h).to receive(:api_request)
          .and_return([{ "choices" => [{ "message" => { "content" => "asked the model again" }, "finish_reason" => "stop" }] }])
      end
    end

    before do
      stub_const("APPS", { "ImageGeneratorGrok" => app })
      stub_const("CONFIG", {})
      Monadic::Utils::ToolDispatchGuard.record!(session, "ImageGeneratorGrok",
                                                [{ "name" => "create_image" }, { "name" => "declared" }])
      fake_generator
    end

    def call(id, name, args)
      { "id" => id, "function" => { "name" => name, "arguments" => args.to_json } }
    end

    it "ends with the image on the workbench: the other calls are not run, and the model is not asked again" do
      sent = []
      reply = in_reply do
        host.send(:process_functions, "ImageGeneratorGrok", session,
                  [call("c1", "create_image", { prompt: "a cat" }), call("c2", "declared", {})],
                  [], 0) { |event| sent << event }
      end
      expect(reply.dig(0, "choices", 0, "message", "content")).to include("grok_image_1.png")
      expect(reply.dig(0, "choices", 0, "message", Monadic::Workbench::Offer::ITEMS_KEY).size).to eq(1)
      expect(host).not_to have_received(:api_request)
      returns = session[:parameters]["function_returns"]
      expect(returns.map { |r| r["call_id"] }).to eq(%w[c1 c2])
      expect(returns.last["content"]).to eq(Monadic::Workbench::Offered.not_executed)
      expect(sent.last).to include("content" => "DONE")
    end

    it "gives a result to every call, a duplicate too, and runs the generator once" do
      args = { prompt: "a cat" }
      in_reply do
        host.send(:process_functions, "ImageGeneratorGrok", session,
                  [call("c1", "declared", {}), call("c2", "create_image", args),
                   call("c3", "create_image", args)], [], 0)
      end
      returns = session[:parameters]["function_returns"]
      expect(returns.map { |r| r["call_id"] }).to contain_exactly("c1", "c2", "c3")
      expect(returns.find { |r| r["call_id"] == "c3" }["content"]).to eq(Monadic::Workbench::Offered.not_executed)
      expect(commands.size).to eq(1)
    end

    it "does not end this reply with an image that is not this reply's" do
      other = Monadic::Workbench::Offered.new(chat_id: chat, request_id: "another", item_id: "i_x", path: "x.png")
      allow(app).to receive(:create_image).and_return(other)
      reply = in_reply do
        host.send(:process_functions, "ImageGeneratorGrok", session,
                  [call("c1", "create_image", { prompt: "a" })], [], 0)
      end
      expect(reply.dig(0, "choices", 0, "message")).not_to have_key(Monadic::Workbench::Offer::ITEMS_KEY)
      expect(reply.dig(0, "choices", 0, "message", "content")).to eq("asked the model again")
    end
  end
end
