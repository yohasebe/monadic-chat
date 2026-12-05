# frozen_string_literal: true

require_relative "../../spec_helper"
require "tmpdir"
require "stringio"
require_relative "../../../lib/monadic/workspace/ids"
require_relative "../../../lib/monadic/workbench/channel"
require_relative "../../../lib/monadic/workbench/made"
require_relative "../../../lib/monadic/agents/image_analysis_agent"
require_relative "../../../lib/monadic/shared_tools/media"
require_relative "../../../lib/monadic/utils/privacy/taint"
require_relative "../../../lib/monadic/utils/websocket"
require "monadic/utils/websocket/sts_stream_handler"

# analyze_media: a video or audio item the user put in the Files area of the
# work screen, named by its id only, analysed on the chat's own provider; the
# run kept in the chat's folder and used again for the same file in the same
# chat.
RSpec.describe MonadicSharedTools::Media do
  around do |example|
    Dir.mktmpdir("media-tool-spec") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      @data = File.realpath(@data)
      example.run
    end
  end

  let(:store) { Monadic::Workbench::Store.new(File.join(@state, "workbench")) }
  let(:ledger) { Monadic::Workspace::Ledger.new(File.join(@state, "ledger.json")) }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:request_id) { Monadic::Workspace::Ids.generate(:request) }
  let(:user) { { actor: :user, source: :panel, tab: "tab-1", generation: 1 } }
  let(:agent_origin) { { actor: "agent", source: "tool", tab: "tab-1", generation: 1 } }
  let(:mp4) { "\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isom".b + ("x" * 2000) }
  let(:mp3) { "ID3\x04\x00\x00\x00\x00\x00\x00 a talk".b }
  let(:provider) { "openai" }
  let(:host) { host_for(provider) }
  let(:words) { Monadic::Utils::Privacy::Words }
  let(:taint) { Monadic::Utils::Privacy::Taint }

  # What left this process: every HTTP request (address and body), every
  # command run in a container, and every transcription started.
  let(:requests) { [] }
  let(:commands) { [] }
  let(:transcriptions) { [] }
  let(:vision_reply) { "At 00:00 a deer crosses the road." }
  let(:spoken) { "Hello there." }
  let(:old_scripts) { false }

  let(:frames_json) do
    { "schema_version" => 1, "duration_ms" => 3000, "timestamp_source" => "container",
      "frames" => [{ "frame_id" => "f0", "source_frame_index" => 0, "timestamp_ms" => 0,
                     "image" => "iVBORw0KGgo=", "mime_type" => "image/png" }] }
  end
  let(:segments_doc) do
    { "schema" => "speech-segments", "schema_version" => 1, "sample_rate_hz" => 24_000,
      "timebase" => "video_relative_samples", "status" => "complete",
      "segments" => [{ "segment_id" => "seg000001", "start_sample" => 24_000, "end_sample" => 72_000 }] }
  end
  let(:transcript) do
    segments_doc.merge("schema" => "timed-transcript", "status" => "complete",
                       "segments" => [segments_doc["segments"][0].merge("status" => "complete", "text" => spoken)])
  end

  def host_for(name)
    Class.new do
      include ImageAnalysisAgent
      include AudioTranscriptionAgent
      include MonadicSharedTools::Media::Tools

      attr_accessor :settings
    end.new.tap { |app| app.settings = { "provider" => name } }
  end

  def session_of(chat_id = chat)
    { Monadic::Workspace::Chats::SESSION_KEY => chat_id, messages: [], parameters: { "app_name" => "MediaSpec" } }
  end

  let(:session) { session_of }

  def caller_for(chat_id = chat, of: session)
    Monadic::Workbench::Caller.new(chat_id: chat_id, epoch: Monadic::Workspace::Chats.epoch(chat_id),
                                   request_id: request_id, session: of, tab: "tab-1", generation: 1)
  end

  def put(name, bytes, chat_id: chat, origin: user, attachment_id: nil)
    File.binwrite(File.join(@data, name), bytes)
    item, = Monadic::Workbench::Board.for(chat_id, store: store)
                                     .add_file(path: name, origin: origin, epoch: Monadic::Workspace::Chats.epoch(chat_id),
                                               attachment_id: attachment_id)
    item
  end

  def analyze(item, chat_id: chat, of: session, **args)
    host.analyze_media(item: item, session: of, workbench: caller_for(chat_id, of: of), **args)
  end

  def response(body)
    double(status: double(success?: true), body: JSON.generate(body))
  end

  before do
    Monadic::Workbench::Board.reset!
    Monadic::Workbench::Board.live = ->(t) { t == "tab-1" ? 1 : nil }
    Monadic::Workbench::Made.reset!
    allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
    allow(Monadic::Workspace::Ledger).to receive(:default).and_return(ledger)
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(Monadic::Workbench::Channel).to receive(:changed)
    stub_const("CONFIG", { "OPENAI_API_KEY" => "sk-spec", "ANTHROPIC_API_KEY" => "sk-ant-spec",
                           "GEMINI_API_KEY" => "g-spec", "XAI_API_KEY" => "x-spec", "MISTRAL_API_KEY" => "m-spec" })
    allow(ImageAnalysisAgent).to receive(:vision_model_for) { |name| "#{name}-vision" }
    allow(AudioTranscriptionAgent).to receive(:segment_model_for) { |name, _selected| "#{name}-stt" }

    # The provider's API, played here.
    allow(HTTP).to receive(:headers) do |headers|
      client = Object.new
      client.define_singleton_method(:timeout) { |**| self }
      log = requests
      reply = vision_reply
      outer = self
      client.define_singleton_method(:post) do |uri, json:|
        log << { uri: uri.to_s, body: json, headers: headers }
        if uri.to_s.include?("anthropic")
          outer.response({ "content" => [{ "type" => "text", "text" => reply }] })
        else
          outer.response({ "choices" => [{ "message" => { "content" => reply } }] })
        end
      end
      client
    end
    # The Python container: the probe, the frame extractor and the speech
    # segmenter, each writing into the folder it is given.
    allow(Monadic::Shell).to receive(:exec) do |container:, argv:, **|
      commands << argv
      # Scripts of a Python container made before a part could be asked for.
      if old_scripts && (argv.include?("--start") || argv.include?("--end"))
        next ["", "usage: x\nerror: unrecognized arguments: --start 1.000", double(success?: false)]
      end
      if argv.first == "ffprobe"
        audio = argv.last.end_with?(".mp3")
        answer = if audio
                   { "streams" => [{ "codec_type" => "audio", "codec_name" => "mp3" }],
                     "format" => { "format_name" => "mp3", "duration" => "60.0" } }
                 else
                   { "streams" => [{ "codec_type" => "video", "codec_name" => "h264", "width" => 640, "height" => 360,
                                     "disposition" => { "attached_pic" => 0 } },
                                   { "codec_type" => "audio", "codec_name" => "aac" }],
                     "format" => { "format_name" => "mov,mp4,m4a,3gp,3g2,mj2", "duration" => "3.0" } }
                 end
        next [answer.to_json, "", double(success?: true)]
      end
      out = File.join(@data, argv[3].delete_prefix("/monadic/data/"))
      if argv[1] == VideoAnalyzeAgent::SEGMENT_SCRIPT
        File.write(File.join(out, "segments.json"), segments_doc.to_json)
        File.binwrite(File.join(out, "audio_24k.pcm"), "\0" * 1000)
      else
        # A run of the frame extractor can be held here (two calls made together).
        @frames_started&.push(true)
        @frames_gate&.pop
        File.write(File.join(out, "frames_20261203_120000_000001.json"), frames_json.to_json)
        File.binwrite(File.join(out, "audio_20261203_120000.mp3"), "ID3")
      end
      ["", "", double(success?: true)]
    end
    allow(Monadic::Utils::SegmentTranscriber).to receive(:new) do |**args|
      transcriptions << args
      double(run: transcript)
    end
    allow(Monadic::Utils::SegmentTranscriber::Batch).to receive(:new) do |**args|
      transcriptions << args
      double(run: transcript)
    end
    allow(Monadic::Workspace::Artifacts).to receive(:store!).and_return(nil)
  end

  after do
    Monadic::Workspace::Ledger.clear_unsettled!
    words::LOCK.synchronize { words::TABLES.clear }
    taint::LOCK.synchronize { taint::CHATS.clear }
  end

  describe "the item it takes" do
    it "describes a video the user put there, with its speech, on the chat's provider" do
      result = analyze(put("clip.mp4", mp4)["id"])
      expect(result).to include("Media: clip.mp4 (video, 00:03)", "Picture (OpenAI openai-vision, 1 frame 00:00–00:00",
                                vision_reply, "Speech (OpenAI openai-stt", "[00:01–00:03] #{spoken}")
      expect(result).to match(%r{Kept: .*\(conversations/[^/]+/artifacts/j_[a-z0-9]{16}/\)})
      expect(requests.map { |r| r[:uri] }).to eq(["https://api.openai.com/v1/chat/completions"])
      expect(transcriptions.size).to eq(1)
    end

    it "transcribes an audio file with times" do
      result = analyze(put("talk.mp3", mp3)["id"])
      expect(result).to include("Media: talk.mp3 (audio)", "Speech (OpenAI openai-stt", "[00:01–00:03] #{spoken}")
      expect(requests).to be_empty
    end

    it "refuses an id that is no board item's without reading the board or any file" do
      expect(Monadic::Workbench::Board).not_to receive(:existing)
      expect(Monadic::Utils::SharedPathGuard).not_to receive(:command_path)
      ["../clip.mp4", "/data/clip.mp4", "/monadic/data/clip.mp4", "clip.mp4", "i_abc",
       Monadic::Workspace::Ids.generate(:attachment), "", nil].each do |id|
        expect(analyze(id)).to eq("Error: #{Monadic::Workbench::MediaItem::NOT_ON_SCREEN}")
      end
      expect(commands).to be_empty
    end

    it "takes no file name, path or attachment id beside the item" do
      item = put("clip.mp4", mp4)["id"]
      expect { host.analyze_media(item: item, file: "clip.mp4", workbench: caller_for) }.to raise_error(ArgumentError)
      expect { host.analyze_media(item: item, attachment_id: "a_x", workbench: caller_for) }.to raise_error(ArgumentError)
      expect(commands).to be_empty
    end

    it "refuses an item of another chat's work screen" do
      other = Monadic::Workspace::Ids.generate(:chat)
      item = put("clip.mp4", mp4, chat_id: other)["id"]
      expect(analyze(item)).to eq("Error: #{Monadic::Workbench::MediaItem::NOT_ON_SCREEN}")
      expect(commands).to be_empty
    end

    it "refuses an item the AI put there or opened" do
      item = put("clip.mp4", mp4, origin: agent_origin)["id"]
      expect(analyze(item)).to eq("Error: #{Monadic::Workbench::MediaItem::NOT_PLACED_BY_USER}")
      expect(commands).to be_empty
    end

    it "keeps an item the user brought there the user's after the AI shows it again" do
      item = put("clip.mp4", mp4)["id"]
      board = Monadic::Workbench::Board.for(chat, store: store)
      epoch = Monadic::Workspace::Chats.epoch(chat)
      board.move(item_id: item, to: "stash", origin: agent_origin, epoch: epoch)
      board.move(item_id: item, to: "current", origin: agent_origin, epoch: epoch)
      expect(board.item(item)["by"]).to eq("agent")
      expect(analyze(item)).to include("Media: clip.mp4 (video")
    end

    it "keeps an item the AI brought there the AI's after the user opens it again" do
      File.binwrite(File.join(@data, "clip.mp4"), mp4)
      board = Monadic::Workbench::Board.for(chat, store: store)
      epoch = Monadic::Workspace::Chats.epoch(chat)
      item, = board.add_file(path: "clip.mp4", origin: agent_origin, epoch: epoch)
      board.move(item_id: item["id"], to: "stash", origin: agent_origin, epoch: epoch)
      board.move(item_id: item["id"], to: "current", origin: user, epoch: epoch)
      expect(board.item(item["id"])["by"]).to eq("user")
      expect(analyze(item["id"])).to eq("Error: #{Monadic::Workbench::MediaItem::NOT_PLACED_BY_USER}")
    end

    it "takes the board's placer for an item kept without an origin" do
      item = put("clip.mp4", mp4)
      %w[user agent].each do |by|
        allow(Monadic::Workbench::Board).to receive(:existing).with(chat)
                                                               .and_return(double(item: item.except("origin").merge("by" => by)))
        expect(Monadic::Workbench::MediaItem.placer(item.except("origin").merge("by" => by))).to eq(by)
      end
      expect(analyze(item["id"])).to eq("Error: #{Monadic::Workbench::MediaItem::NOT_PLACED_BY_USER}")
    end

    it "refuses an item put away" do
      item = put("clip.mp4", mp4)["id"]
      Monadic::Workbench::Board.for(chat, store: store)
                               .move(item_id: item, to: "stash", origin: agent_origin, epoch: Monadic::Workspace::Chats.epoch(chat))
      expect(analyze(item)).to eq("Error: #{Monadic::Workbench::Board::PUT_AWAY}")
      expect(commands).to be_empty
    end

    it "refuses a file changed after it was put there, and a different attachment" do
      item = put("clip.mp4", mp4)["id"]
      File.binwrite(File.join(@data, "clip.mp4"), mp4 + "more")
      expect(analyze(item)).to eq("Error: #{Monadic::Workbench::MediaItem::CHANGED}")

      id = Monadic::Workspace::Ids.generate(:attachment)
      attached = put("talk.mp3", mp3, attachment_id: id)
      allow(Monadic::Workspace::Attachments).to receive(:resolve!)
        .and_return({ attachment_id: id, sha256: "0" * 64, path: File.join(@data, "talk.mp3") })
      expect(analyze(attached["id"])).to eq("Error: #{Monadic::Workbench::MediaItem::CHANGED}")
      expect(commands.grep_v(->(argv) { argv.first == "ffprobe" })).to be_empty
    end

    it "refuses an item of the whiteboard or browser area" do
      item = put("clip.mp4", mp4)
      %w[whiteboard browser].each do |area|
        board = double(item: item.merge("area" => area))
        allow(Monadic::Workbench::Board).to receive(:existing).with(chat).and_return(board)
        expect(analyze(item["id"])).to eq("Error: that item is of the browser or the whiteboard, not a file")
      end
      expect(commands).to be_empty
    end

    it "refuses an item that is no video or audio" do
      item = put("notes.md", "# notes")["id"]
      expect(analyze(item)).to eq("Error: that item is not video or audio")
    end

    it "never names the file's path in a refusal" do
      item = put("secret-name.mp4", mp4)["id"]
      File.binwrite(File.join(@data, "secret-name.mp4"), "changed")
      expect(analyze(item)).not_to include("secret-name", @data)
    end
  end

  describe "the provider it sends to" do
    it "sends a Claude chat's video frames to Claude only, and transcribes nothing" do
      host = host_for("anthropic")
      result = host.analyze_media(item: put("clip.mp4", mp4)["id"], session: session, workbench: caller_for)
      expect(requests.map { |r| r[:uri] }).to eq(["https://api.anthropic.com/v1/messages"])
      expect(transcriptions).to be_empty
      expect(commands.map { |argv| argv[1] }).not_to include(VideoAnalyzeAgent::SEGMENT_SCRIPT)
      expect(result).to include("(Not transcribed: Claude has no speech-to-text.)")
    end

    it "refuses a Claude chat's audio with a fixed reason, sending nothing anywhere" do
      host = host_for("anthropic")
      expect(host).not_to receive(:audio_transcription_agent)
      expect(host).not_to receive(:transcribe_audio_bytes)
      result = host.analyze_media(item: put("talk.mp3", mp3)["id"], session: session, workbench: caller_for)
      expect(result).to eq("Error: Claude has no speech-to-text, so an audio file cannot be analysed in this chat.")
      expect(requests).to be_empty
      expect(transcriptions).to be_empty
      expect(commands).to be_empty
    end

    %w[gemini grok].each do |name|
      it "keeps a #{name} chat's frames and speech on #{name}" do
        host = host_for(name)
        expect(host).to receive(:transcribe_audio_bytes).at_least(:once).and_return(spoken)
        allow(Monadic::Utils::SegmentTranscriber::Batch).to receive(:new) do |transcribe:, **args|
          transcriptions << args.merge(transcribe: transcribe)
          transcribe.call("RIFF")
          double(run: transcript)
        end
        host.analyze_media(item: put("clip.mp4", mp4)["id"], session: session, workbench: caller_for)
        normalized = Monadic::Utils::ProviderCapabilities.normalize(name)
        host_name = { "google" => "generativelanguage.googleapis.com", "xai" => "api.x.ai" }.fetch(normalized)
        expect(requests.map { |r| URI(r[:uri]).host }).to eq([host_name])
        expect(transcriptions.map { |t| t[:model] }).to eq(["#{normalized}-stt"])
      end
    end

    %w[mistral cohere deepseek ollama].each do |name|
      it "runs nothing for a #{name} chat" do
        host = host_for(name)
        expect(host.analyze_media(item: put("clip.mp4", mp4)["id"], session: session, workbench: caller_for))
          .to eq(described_class::NOT_HERE)
        expect(requests + commands + transcriptions).to be_empty
      end
    end
  end

  describe "the reply it gives" do
    it "never publishes the video nor embeds it" do
      id = Monadic::Workspace::Ids.generate(:attachment)
      item = put("clip.mp4", mp4, attachment_id: id)
      allow(Monadic::Workspace::Attachments).to receive(:resolve!)
        .and_return({ attachment_id: id, sha256: item.dig("file", "sha256"), path: File.join(@data, "clip.mp4"),
                      workspace_id: nil })
      expect(Monadic::Workspace::Publications).not_to receive(:create!).with(hash_including(kind: "attachment"))
      result = analyze(item["id"])
      expect(result).to include(vision_reply)
      expect(result).not_to include("Video for display", "<video", "/data/pub_")
    end

    it "cuts a long transcript at a line, saying where the rest is" do
      long = Array.new(1200) { |i| segments_doc["segments"][0].merge("segment_id" => format("seg%06d", i + 1), "status" => "complete", "text" => "word " * 10) }
      allow(Monadic::Utils::SegmentTranscriber).to receive(:new).and_return(double(run: transcript.merge("segments" => long)))
      result = analyze(put("talk.mp3", mp3)["id"])
      speech = result[/openai-stt[^\n]*\n(.*)\nKept:/m, 1]
      expect(speech.length).to be <= described_class::TRANSCRIPT_CHARS + 200
      expect(speech).to match(%r{\(Cut here: \d+ more characters of the transcript are in conversations/[^ ]+/transcript\.json\.\)\z})
    end
  end

  describe "using a run again" do
    it "takes the frames and speech of an earlier run of the same file in the same chat" do
      item = put("clip.mp4", mp4)["id"]
      first = analyze(item)
      runs = commands.size
      second = analyze(item)
      expect(commands.size).to eq(runs)
      expect(transcriptions.size).to eq(1)
      expect(requests.size).to eq(1)
      expect(second).to eq(first)

      analyze(item, question: "What colour is the deer?")
      expect(commands.size).to eq(runs)
      expect(transcriptions.size).to eq(1)
      expect(requests.size).to eq(2)
      expect(requests.last[:body][:messages][0][:content][0][:text]).to include("What colour is the deer?")
    end

    it "makes the frames and speech once for two calls made together" do
      item = put("clip.mp4", mp4)["id"]
      @frames_started = Queue.new
      @frames_gate = Queue.new
      calls = Array.new(2) { Thread.new { analyze(item) } }
      @frames_started.pop(timeout: 5)
      deadline = Time.now + 5
      sleep 0.01 until calls.all? { |call| call.status == "sleep" } || Time.now > deadline
      # Enough for every run of the extractor that started, were there two.
      2.times { @frames_gate << true }
      answers = calls.map { |call| call.join(5)&.value }

      expect(answers.compact.size).to eq(2)
      expect(answers.first).to eq(answers.last)
      expect(transcriptions.size).to eq(1)
      expect(commands.count { |argv| argv.first != "ffprobe" && argv[1] != VideoAnalyzeAgent::SEGMENT_SCRIPT }).to eq(1)
      expect(described_class::RUNS).to be_empty
    end

    it "lets the next call make the run when the one making it was stopped" do
      item = put("clip.mp4", mp4)["id"]
      @frames_started = Queue.new
      @frames_gate = Queue.new
      stopped = Thread.new { analyze(item) }
      @frames_started.pop(timeout: 5)
      stopped.kill
      stopped.join(5)
      @frames_started = @frames_gate = nil
      following = Thread.new { analyze(item) }

      expect(following.join(5)&.value).to include("a deer crosses the road")
      expect(described_class::RUNS).to be_empty
    end

    it "runs again for a detailed analysis, and in another chat with the same file" do
      item = put("clip.mp4", mp4)["id"]
      analyze(item)
      analyze(item, detailed: true)
      expect(transcriptions.size).to eq(2)

      other = Monadic::Workspace::Ids.generate(:chat)
      other_session = session_of(other)
      result = analyze(put("clip.mp4", mp4, chat_id: other)["id"], chat_id: other, of: other_session)
      expect(transcriptions.size).to eq(3)
      mine = ledger.workspace_for_chat(chat)[:relative_dir]
      theirs = ledger.workspace_for_chat(other)[:relative_dir]
      expect(result).to include("(#{theirs}/artifacts/j_")
      expect(result).not_to include(mine)
    end

    it "does not keep a run whose speech failed, so the next call makes it again" do
      allow(Monadic::Utils::SegmentTranscriber).to receive(:new) do |**args|
        transcriptions << args
        double(run: transcript.merge("status" => "partial"))
      end
      item = put("clip.mp4", mp4)["id"]
      analyze(item)
      analyze(item)
      expect(transcriptions.size).to eq(2)
    end
  end

  describe "what it puts on the work screen" do
    def board
      Monadic::Workbench::Board.for(chat, store: store)
    end

    def transcript_items
      board.snapshot[:items].select { |i| i[:path].to_s.end_with?(" transcript.md") }
    end

    it "shows the timed transcript as the AI's Markdown item in the Files area" do
      result = analyze(put("clip.mp4", mp4)["id"])
      item = transcript_items.first
      expect(item).to include(by: "agent", area: Monadic::Workbench::Area::FILES, name: "clip transcript.md")
      expect(item[:path]).to match(%r{\Aconversations/[^/]+/artifacts/j_[a-z0-9]{16}/clip transcript\.md\z})
      text = File.read(File.join(@data, item[:path]))
      expect(text).to start_with("# Transcript of clip.mp4\n\n")
      expect(text).to include("\n\n[00:01–00:03] #{spoken}\n")
      expect(result).to include("On the work screen: the transcript with its times is shown in the Files tab (#{item[:path]}).")
    end

    it "shows an audio file's transcript, and the same item again for a run used again" do
      item = put("talk.mp3", mp3)["id"]
      analyze(item)
      analyze(item)
      expect(transcript_items.map { |i| i[:name] }).to eq(["talk transcript.md"])
    end

    it "shows no transcript where the speech was not transcribed" do
      result = host_for("anthropic").analyze_media(item: put("clip.mp4", mp4)["id"], session: session, workbench: caller_for)
      expect(transcript_items).to be_empty
      expect(result).not_to include("On the work screen")
    end

    it "brings the Files tab forward after a run, and nothing after an error" do
      focus = Monadic::Workbench::Focus
      expect(focus.area_for(board, tool_name, {})).to eq(Monadic::Workbench::Area::FILES)
      expect(focus.succeeded?(analyze(put("clip.mp4", mp4)["id"]))).to be(true)
      expect(focus.succeeded?(analyze("i_00000000000000000000"))).to be(false)
    end

    def tool_name = described_class::TOOL

    context "with the subtitles kept" do
      before do
        allow(Monadic::Workspace::Artifacts).to receive(:store!).and_return({ artifact_id: "art_1" })
        allow(Monadic::Workspace::Publications).to receive(:create!).and_return({ name: "pub_1" })
      end

      it "puts the run's subtitles on the video's player, for its version" do
        video = put("clip.mp4", mp4)
        analyze(video["id"])
        path = board.subtitles_of(video["id"], sha256: video.dig("file", "sha256"))
        expect(path).to match(%r{\Aconversations/[^/]+/artifacts/j_[a-z0-9]{16}/transcript\.vtt\z})
        expect(File.read(File.join(@data, path))).to start_with("WEBVTT")
        expect(board.snapshot[:items].find { |i| i[:id] == video["id"] }[:subtitles]).to be(true)

        File.binwrite(File.join(@data, "clip.mp4"), mp4 + "more")
        changed, = board.add_file(path: "clip.mp4", origin: user, epoch: Monadic::Workspace::Chats.epoch(chat))
        expect(board.subtitles_of(video["id"], sha256: changed.dig("file", "sha256"))).to be_nil
        expect(board.snapshot[:items].find { |i| i[:id] == video["id"] }[:subtitles]).to be_nil
      end

      it "puts no subtitles on an audio item" do
        audio = put("talk.mp3", mp3)
        analyze(audio["id"])
        expect(board.subtitles_of(audio["id"], sha256: audio.dig("file", "sha256"))).to be_nil
      end
    end
  end

  describe "a part of the file" do
    def runs(script)
      commands.select { |argv| argv[1] == script }
    end

    it "takes seconds or minutes:seconds and gives the part to both scripts" do
      result = analyze(put("clip.mp4", mp4)["id"], start: "0:01", end: 2)
      expect(runs(VideoAnalyzeAgent::EXTRACT_SCRIPT).first).to include("--start", "1.000", "--end", "2.000")
      expect(runs(VideoAnalyzeAgent::SEGMENT_SCRIPT).first.last(4)).to eq(["--start", "1.000", "--end", "2.000"])
      expect(result).to include("Media: clip.mp4 (video, 00:03; part 00:01–00:02)")
    end

    it "gives an audio file's part to the speech segmenter, from a start to the end" do
      result = analyze(put("talk.mp3", mp3)["id"], start: "30.5")
      expect(runs(VideoAnalyzeAgent::SEGMENT_SCRIPT).first).to include("--timeline", "audio")
      expect(runs(VideoAnalyzeAgent::SEGMENT_SCRIPT).first.last(2)).to eq(["--start", "30.500"])
      expect(result).to include("Media: talk.mp3 (audio; part from 00:30)")
    end

    it "reads seconds, minutes:seconds and hours:minutes:seconds" do
      expect(described_class.part(90, nil)).to eq([90.0, nil])
      expect(described_class.part("1:30", "2:05.5")).to eq([90.0, 125.5])
      expect(described_class.part(nil, "1:02:03")).to eq([0.0, 3723.0])
    end

    it "takes the whole file for no part, a start at zero, or empty times" do
      [{}, { start: 0 }, { start: "", end: "" }].each do |part|
        commands.clear
        analyze(put("clip.mp4", mp4)["id"], **part)
        runs(VideoAnalyzeAgent::EXTRACT_SCRIPT).each { |argv| expect(argv).not_to include("--start", "--end") }
      end
    end

    it "refuses times that are not times, or a start not before the end, before reading anything" do
      item = put("clip.mp4", mp4)["id"]
      {
        { start: "abc" } => "Error: start must be seconds (90) or minutes:seconds (1:30).",
        { end: "1:75" } => "Error: end must be seconds (90) or minutes:seconds (1:30).",
        { start: -5 } => "Error: start must be seconds (90) or minutes:seconds (1:30).",
        { start: Float::NAN } => "Error: start must be seconds (90) or minutes:seconds (1:30).",
        { start: "1; rm -rf /" } => "Error: start must be seconds (90) or minutes:seconds (1:30).",
        { start: "--end" } => "Error: start must be seconds (90) or minutes:seconds (1:30).",
        { start: true } => "Error: start must be seconds (90) or minutes:seconds (1:30).",
        { start: "2", end: "1" } => "Error: start must be before end.",
        { start: "1:00", end: "60" } => "Error: start must be before end."
      }.each do |part, said|
        expect(analyze(item, **part)).to eq(said), part.inspect
      end
      expect(commands).to be_empty
    end

    it "refuses a part outside the file, by its length, before taking frames" do
      item = put("clip.mp4", mp4)["id"]
      expect(analyze(item, start: 1, end: 4)).to eq("Error: end is after the end of the file (00:03).")
      expect(analyze(item, start: 3)).to eq("Error: start is at or after the end of the file (00:03).")
      expect(commands.map(&:first).uniq).to eq(["ffprobe"])
    end

    it "keeps a run of a part apart from a run of the whole" do
      item = put("clip.mp4", mp4)["id"]
      analyze(item)
      analyze(item, start: 1, end: 2)
      analyze(item, start: 1, end: 2)
      expect(transcriptions.size).to eq(2)
      expect(runs(VideoAnalyzeAgent::EXTRACT_SCRIPT).size).to eq(2)
    end

    it "runs the whole file after a run of a part" do
      item = put("clip.mp4", mp4)["id"]
      analyze(item, start: 1, end: 2)
      expect(analyze(item)).to include("Media: clip.mp4 (video, 00:03)")
      analyze(item)
      expect(transcriptions.size).to eq(2)
      expect(runs(VideoAnalyzeAgent::EXTRACT_SCRIPT).size).to eq(2)
    end

    context "with a Python container that takes no part" do
      let(:old_scripts) { true }

      it "says the container needs a rebuild for a video" do
        expect(analyze(put("clip.mp4", mp4)["id"], start: 1)).to eq("Error: #{VideoAnalyzeAgent::OLD_PYTHON_PART}")
      end

      it "says the container needs a rebuild for an audio file, and never transcribes the whole file instead" do
        expect(host).not_to receive(:audio_transcription_agent)
        expect(analyze(put("talk.mp3", mp3)["id"], start: 1)).to eq("Error: #{VideoAnalyzeAgent::OLD_PYTHON_PART}")
        expect(transcriptions).to be_empty
      end
    end
  end

  describe "the log" do
    it "says the provider, model, kind and outcome, never what was said or shown nor a file's name" do
      CONFIG["EXTRA_LOGGING"] = true
      allow(Monadic::Utils::SegmentTranscriber).to receive(:new)
        .and_return(double(run: transcript.merge("segments" => [transcript["segments"][0].merge("text" => "MARKER-SPEECH")])))
      out = StringIO.new
      err = StringIO.new
      original = [$stdout, $stderr]
      $stdout = out
      $stderr = err
      begin
        analyze(put("MARKER-NAME.mp4", mp4)["id"])
        analyze(put("MARKER-TALK.mp3", mp3)["id"])
      ensure
        $stdout, $stderr = original
      end
      logged = out.string + err.string
      expect(logged).to include("[Media] provider=openai", "kind=video outcome=ok", "kind=audio outcome=ok")
      expect(logged).not_to include("MARKER", "deer", @data)
    end
  end

  describe "where it is offered" do
    let(:guard) { Monadic::Utils::ToolDispatchGuard }
    let(:manager) { Monadic::Utils::ProgressiveToolManager }
    let(:tool) { described_class::TOOL }

    def apps(**desks)
      stub_const("APPS", desks.to_h do |name, (provider, desk)|
        [name.to_s, Struct.new(:settings).new({ provider: provider, desk: desk }.compact)]
      end)
    end

    def chat_in(app) = { chat_id: Monadic::Workspace::Ids.generate(:chat), messages: [], parameters: { "app_name" => app } }

    def refused?(session, app)
      guard.record!(session, app, [{ "type" => "function", "function" => { "name" => tool } }])
      !guard.refusal(session, app, tool).nil?
    end

    before do
      apps(Plain: ["openai", nil], NoMedia: ["openai", { media: false }], NoFiles: ["openai", { files: false }],
           Claude: ["claude", nil], Mistral: ["mistral", nil], Cohere: ["cohere", nil], DeepSeek: ["deepseek", nil],
           Ollama: ["ollama", nil])
    end

    it "is offered where the provider can run it with its key" do
      expect(manager.closed_tool_names(chat_in("Plain"))).not_to include(tool)
      expect(manager.closed_tool_names(chat_in("Claude"))).not_to include(tool)
      expect(refused?(chat_in("Plain"), "Plain")).to be(false)
    end

    it "is closed, and refused at dispatch, for desk media false or files false" do
      %w[NoMedia NoFiles].each do |app|
        session = chat_in(app)
        expect(manager.closed_tool_names(session)).to include(tool)
        expect(refused?(session, app)).to be(true)
      end
    end

    it "is closed for a provider that cannot run it, and without the provider's key" do
      %w[Mistral Cohere DeepSeek Ollama].each { |app| expect(manager.closed_tool_names(chat_in(app))).to include(tool) }
      CONFIG.delete("OPENAI_API_KEY")
      expect(manager.closed_tool_names(chat_in("Plain"))).to include(tool)
    end

    it "is closed in a chat that hides words, and refused at dispatch" do
      session = chat_in("Plain")
      words.start!(session).confirm!("Ada Lovelace", "PERSON")
      expect(manager.closed_tool_names(session)).to include(tool)
      expect(refused?(session, "Plain")).to be(true)
      expect(manager::SINK_TOOL_GROUPS[:media]).to eq(:work_screen)
    end

    it "is not added to an app whose provider has no analysis of its own" do
      names = lambda do |provider|
        state = MonadicDSL.app("MediaSpec#{provider.capitalize}") do
          description "x"
          llm { provider provider }
        end
        tools = state.settings[:tools]
        list = tools.is_a?(Hash) ? Array(tools["function_declarations"] || tools[:function_declarations]) : Array(tools)
        list.map { |t| guard.name_of(t) }
      end
      %w[openai claude gemini grok].each { |p| expect(names.call(p)).to include(tool), p }
      %w[mistral cohere deepseek ollama].each { |p| expect(names.call(p)).not_to include(tool), p }
    end

    it "is not a tool of Live Conversation nor of the MCP agent's safe groups" do
      expect(WebSocketHelper::STS_TOOLS.keys).not_to include(tool)
      expect(MonadicSharedTools::Registry::SAFE_GROUPS).not_to include(:media)
    end

    it "takes no hidden word back into the question: the provider gets the placeholder" do
      table = words.start!(session_of(Monadic::Workspace::Ids.generate(:chat)))
      table.confirm!("Ada Lovelace", "PERSON")
      item = put("clip.mp4", mp4)["id"]
      words.request do
        words.sent_with(table.snapshot)
        given = words.tool_arguments(tool, { item: item, question: "Is <<PERSON_1>> in it?" })
        expect(given[:question]).to eq("Is <<PERSON_1>> in it?")
        host.analyze_media(**given, session: session, workbench: caller_for)
      end
      sent = JSON.generate(requests.map { |r| r[:body] })
      expect(sent).to include("<<PERSON_1>>")
      expect(sent).not_to include("Ada", "Lovelace")
      expect(words::RESTORED_ARGUMENTS.keys).not_to include(tool)
    end
  end
end
