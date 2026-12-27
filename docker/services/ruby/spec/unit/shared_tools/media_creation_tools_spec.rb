# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/mdsl_source"
require "json"
require_relative "../../../lib/monadic/shared_tools/media_creation"
require_relative "../../../lib/monadic/shared_tools/registry"
require_relative "../../../lib/monadic/workspace"

# create_video and create_music: one generation request for a call, made by
# the chat's own provider from the description and the work screen items
# the call names. The requests are counted on stand-ins for the generators.
RSpec.describe MonadicSharedTools::MediaCreation do
  let(:sent) { [] }
  let(:answers) { [] }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:desk) { Struct.new(:chat_id, :request_id).new(chat, "q1") }
  let(:session) { { messages: [{ "role" => "user", "images" => [{ "data" => "data:image/png;base64,eA==" }] }] } }
  let(:made) { { "success" => true, "notice" => "The video is on the work screen as clip.mp4.", "model" => "m-1" }.to_json }
  let(:texts) { MonadicSharedTools::MediaCreation }

  def tool_of(mod, generator)
    given_list = sent
    said = answers
    done = made
    Class.new do
      include mod

      define_method(generator) do |**given|
        given_list << given
        said.shift || done
      end
    end.new
  end

  describe MonadicSharedTools::MediaCreation::GeminiVideoTools do
    let(:tool) { tool_of(described_class, :generate_video_with_gemini) }

    it "makes one video from the description and the item named, and from no image of the conversation" do
      told = tool.create_video(prompt: " A fox runs ", item: "i_1", aspect_ratio: "9:16", duration: "5", avoid: "people",
                               session: session, workbench: desk)

      expect(sent).to eq([{ prompt: "A fox runs", item: "i_1", aspect_ratio: "9:16", duration: 5,
                            negative_prompt: "people", session: session, workbench: desk }])
      expect(told).to eq("The video is on the work screen as clip.mp4. The video was made by Gemini's video model (m-1).")

      tool.create_video(prompt: "A fox", session: session, workbench: desk)
      expect(sent.last).to include(item: "", aspect_ratio: nil, duration: nil, negative_prompt: nil)
    end

    it "sends nothing for a setting the model does not take, no description, a long one or no chat" do
      [{ aspect_ratio: "1:1" }, { duration: 11 }, { duration: 2 }, { duration: "long" }].each do |given|
        expect(tool.create_video(prompt: "A fox", workbench: desk, **given)).to start_with("❌ Nothing was sent:"), given.inspect
      end
      expect(tool.create_video(prompt: " ", workbench: desk)).to eq(texts::NO_PROMPT)
      expect(tool.create_video(prompt: "x" * (texts::PROMPT_CHARS + 1), workbench: desk)).to eq(texts::TOO_LONG)
      expect(tool.create_video(prompt: "A fox", avoid: "x" * (texts::PROMPT_CHARS + 1), workbench: desk)).to eq(texts::TOO_LONG)
      expect(tool.create_video(prompt: "A fox")).to eq(texts::NO_CHAT)
      expect { tool.create_video(prompt: "A fox", workbench: desk, image_path: "a.png") }.to raise_error(ArgumentError)
      expect(sent).to be_empty
    end

    it "says a request that failed is not sent again, and sends none" do
      answers << { "success" => false, "message" => "The provider refused the prompt." }.to_json

      told = tool.create_video(prompt: "A fox", workbench: desk)

      expect(told).to eq("❌ The video was not made: The provider refused the prompt. #{texts::NOT_AGAIN}")
      expect(sent.size).to eq(1)
    end
  end

  describe MonadicSharedTools::MediaCreation::XaiVideoTools do
    let(:tool) { tool_of(described_class, :generate_video_with_grok_imagine) }

    it "makes one video from the description and the item named, by xAI's model" do
      told = tool.create_video(prompt: "A fox runs", item: "i_1", duration: 6, aspect_ratio: "1:1", resolution: "480p",
                               session: session, workbench: desk)

      expect(sent).to eq([{ prompt: "A fox runs", item: "i_1", duration: 6, aspect_ratio: "1:1",
                            resolution: "480p", session: session, workbench: desk }])
      expect(told).to end_with("The video was made by xAI's video model (m-1).")
    end

    it "takes 1 to 15 seconds from a description and 6 to 15 from an image, and sends nothing otherwise" do
      expect(tool.create_video(prompt: "A fox", duration: 1, workbench: desk)).not_to start_with("❌")
      expect(sent.size).to eq(1)
      [{ duration: 5, item: "i_1" }, { duration: 16 }, { duration: 0 }, { resolution: "1080p" },
       { aspect_ratio: "4:3" }].each do |given|
        expect(tool.create_video(prompt: "A fox", workbench: desk, **given)).to start_with("❌ Nothing was sent:"), given.inspect
      end
      expect(sent.size).to eq(1)
    end
  end

  describe MonadicSharedTools::MediaCreation::MetaVideoTools do
    let(:tool) { tool_of(described_class, :generate_video_with_meta) }

    it "makes one video from the description and the item named, by Meta's model" do
      told = tool.create_video(prompt: "A fox runs", item: "i_1", duration: 6, aspect_ratio: "21:9", session: session, workbench: desk)

      expect(sent).to eq([{ prompt: "A fox runs", item: "i_1", duration: 6, aspect_ratio: "21:9", session: session, workbench: desk }])
      expect(told).to end_with("The video was made by Meta's video model (m-1). #{described_class::KEPT} #{described_class::IMAGE_KEPT}")
      expect(tool.create_video(prompt: "A fox", workbench: desk)).to end_with(described_class::KEPT)
    end

    it "sends nothing for a length or proportions the model does not take" do
      [{ duration: 3 }, { duration: 31 }, { aspect_ratio: "2:1" }].each do |given|
        expect(tool.create_video(prompt: "A fox", workbench: desk, **given)).to start_with("❌ Nothing was sent:"), given.inspect
      end
      expect(sent).to be_empty
    end
  end

  describe MonadicSharedTools::MediaCreation::GeminiMusicTools do
    let(:tool) { tool_of(described_class, :generate_music_with_lyria) }
    let(:made) { { "success" => true, "notice" => "The track is on the work screen.", "model" => "l-1" }.to_json }

    it "makes one track from the description and the items named, and from no image of the conversation" do
      told = tool.create_music(prompt: "A calm tune", kind: "clip", items: ["i_1", " ", "i_2"], session: session,
                               workbench: desk)

      expect(sent).to eq([{ prompt: "A calm tune", lyria_model: "clip", output_format: nil, items: %w[i_1 i_2],
                            session: session, workbench: desk }])
      expect(told).to eq("The track is on the work screen. The track was made by Google's music model (l-1).")

      tool.create_music(prompt: "A calm tune", output_format: "wav", session: session, workbench: desk)
      expect(sent.last).to include(lyria_model: "pro", output_format: "wav", items: [])
    end

    it "sends nothing for a kind or format it does not know, or a clip as wav, and takes no model" do
      expect(tool.create_music(prompt: "A tune", output_format: "flac", workbench: desk)).to start_with("❌ Nothing was sent:")
      expect(tool.create_music(prompt: "A tune", kind: "clip", output_format: "wav", workbench: desk)).to start_with("❌ Nothing was sent:")
      expect(tool.create_music(prompt: "A tune", kind: "wav", workbench: desk)).to start_with("❌ Nothing was sent:")
      %i[lyria_model model].each do |name|
        expect { tool.create_music(prompt: "A tune", workbench: desk, name => "x") }.to raise_error(ArgumentError)
      end
      expect(sent).to be_empty
    end

    it "says a request that failed is not sent again" do
      answers << { "success" => false, "error" => "quota" }.to_json
      expect(tool.create_music(prompt: "A tune", workbench: desk))
        .to eq("❌ The track was not made: quota #{texts::NOT_AGAIN}")
    end
  end

  describe "the groups" do
    let(:groups) { %i[video_creation_gemini video_creation_xai video_creation_meta music_creation_gemini] }

    it "are registered with the tools' modules, and the settings a tool takes are the ones its group declares, besides the sentence for the user" do
      groups.each do |name|
        group = MonadicSharedTools::Registry::TOOL_GROUPS.fetch(name)
        mod = Object.const_get(group[:module_name])
        entry = group[:tools].first
        taken = mod.instance_method(entry[:name]).parameters.map(&:last) - %i[session workbench]

        expect(entry[:parameters].map { |p| p[:name] }).to match_array(taken + [:say]), name.to_s
      end
    end

    it "write to the work screen, so that a chat that takes nothing there is not offered them" do
      sinks = Monadic::Utils::ProgressiveToolManager::SINK_TOOL_GROUPS

      groups.each { |name| expect(sinks[name]).to eq(:work_screen), name.to_s }
      expect(Monadic::Workbench::Desk::FILE_GROUPS).to include(*groups)
    end

    it "are opened by the Chat of their own provider, its Live Conversation and the apps based on them, and by no other app" do
      apps = File.expand_path("../../../apps", __dir__)
      files = Dir.glob(File.join(apps, "**", "*.mdsl"))
      opened = groups.to_h do |name|
        [name, files.select { |file| MdslSource.read(file).match?(/^\s*reachable_skills .*:#{name}\b/) }.map { |file| File.basename(file) }]
      end
      of = ->(provider) { MdslSource.with_based(["chat_#{provider}.mdsl", "live_conversation_#{provider}.mdsl"]) }

      expect(files.size).to be > 20
      expect(opened.transform_values(&:sort))
        .to eq(video_creation_gemini: of.call("gemini"), video_creation_xai: of.call("grok"),
                video_creation_meta: MdslSource.with_based(["chat_meta.mdsl"]), music_creation_gemini: of.call("gemini"))
      files.each do |file|
        named = groups.select { |name| MdslSource.read(file).include?(name.to_s) }
        expect(named).to match_array(opened.select { |_, by| by.include?(File.basename(file)) }.keys), File.basename(file)
      end
    end
  end
end
