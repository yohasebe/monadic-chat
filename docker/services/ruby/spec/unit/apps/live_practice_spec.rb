# frozen_string_literal: true

require_relative '../../spec_helper'
require_relative '../../support/mdsl_source'
require_relative '../../../lib/monadic/dsl'
require_relative '../../../lib/monadic/dsl/loader'
require_relative '../../../lib/monadic/utils/websocket'

# Language Practice is Live Conversation with a language teacher in the
# partner's place.
RSpec.describe 'The Language Practice apps' do
  providers = %w[OpenAI Gemini Grok Meta].freeze
  dir = File.expand_path('../../../apps/live_practice', __dir__)

  before(:all) { providers.each { |name| MdslSource.load(File.join(dir, "live_practice_#{name.downcase}.mdsl")) } }

  def settings_of(name) = Object.const_get(name).instance_variable_get(:@settings)

  it 'are those of the providers of Live Conversation, and no other' do
    files = ->(app) { Dir.glob(File.join(dir, '..', app, '*.mdsl')).map { |file| File.basename(file)[/_([a-z]+)\.mdsl\z/, 1] }.sort }
    expect(files.call('live_practice')).to eq(files.call('live_conversation'))
    expect(files.call('live_practice')).to eq(providers.map(&:downcase).sort)
  end

  providers.each do |provider|
    context "of #{provider}" do
      let(:settings) { settings_of("LivePractice#{provider}") }
      let(:base) { settings_of("LiveConversation#{provider}") }

      it 'differ from Live Conversation in what the teacher is told, in the names and in the pause alone' do
        own = %i[initial_prompt app_name display_name description icon sts_vad_silence_ms language_practice user_speech_display]
        differing = (settings.keys | base.keys).map(&:to_sym).uniq.reject do |key|
          (settings[key] || settings[key.to_s]) == (base[key] || base[key.to_s])
        end
        expect(differing).to match_array(own)
        expect(settings[:display_name]).to eq('Language Practice')
        expect(settings[:language_practice]).to be(true)
        expect(settings[:user_speech_display]).to eq('waveform')
        expect(settings[:sts_vad_silence_ms]).to be > base[:sts_vad_silence_ms]
      end

      it "are told the teacher's part and the common rules of speech, and none of the partner's" do
        prompt = settings[:initial_prompt]
        expect(prompt).to include(LivePrompt::SPEECH, LivePrompt::HEARING, LivePrompt::TOOLS, LivePracticePrompt::TEACHER)
        expect(prompt).not_to include(LivePrompt::PARTNER)
        expect(prompt).not_to include(LivePrompt::PAUSES)
        expect(prompt).not_to include("Follow the user's language")
      end
    end
  end

  describe 'the practice of saying things after the teacher' do
    it 'takes a mumbled try for none: no praise, and the example again' do
      expect(LivePracticePrompt::PRACTICE).to match(/mumbled.*not been said yet.*do not praise it.*say it again/)
      expect(LivePracticePrompt::PRONUNCIATION).to include('never praise what you did not hear clearly')
    end

    it 'goes on to a new example after a clear try, and after a set number of tries' do
      expect(LivePracticePrompt::PRACTICE).to match(/heard every word clearly.*new example in the same turn/)
      expect(LivePracticePrompt::PRACTICE).to match(/one example for three tries at most, those you could not hear included/)
    end

    it 'has a sound explained by what to do, and not in the spelling of another language' do
      expect(LivePracticePrompt::PRONUNCIATION).to match(/where the tongue and the lips go/)
      expect(LivePracticePrompt::PRONUNCIATION).to match(/never as the language of the explanation would say or spell it/)
    end
  end

  describe 'the language of the conversation' do
    let(:config) { Monadic::Utils::LanguageConfig }
    let(:host) do
      Class.new do
        include WebSocketHelper

        def initialize(settings) = @settings = settings
        def sts_app_settings = @settings
        public :sts_language_prompt, :sts_heard_language, :sts_practice?
      end
    end

    it 'is the one of the explanations: the chosen one, else the one of the interface' do
      expect(config.system_prompt_for_language('auto', interface: 'ja', practice: true)).to include('explain in Japanese')
      expect(config.system_prompt_for_language('fr', interface: 'ja', practice: true)).to include('explain in French')
      expect(config.system_prompt_for_language('auto', practice: true)).to include('explain in English')
    end

    it 'is not told as the one language to answer in, nor as the one of the last message' do
      %w[auto fr].each do |code|
        text = config.system_prompt_for_language(code, interface: 'ja', practice: true)
        expect(text).not_to include('LANGUAGE MATCHING')
        expect(text).not_to include('MUST respond in')
      end
    end

    it "is not the one the user's speech is transcribed as" do
      state = { language: 'ja', interface: 'ja' }
      expect(host.new({}).sts_heard_language(state)).to eq('ja')
      expect(host.new({}).sts_heard_language(state.merge(practice: true))).to be_nil
    end

    it 'is told to a session as its app is for practice or not' do
      state = { language: 'auto', interface: 'ja' }
      expect(host.new({}).sts_language_prompt(state)).to eq(config.system_prompt_for_language('auto', interface: 'ja'))
      expect(host.new({}).sts_language_prompt(state.merge(practice: true)))
        .to eq(config.system_prompt_for_language('auto', interface: 'ja', practice: true))
      expect(host.new({ language_practice: true }).sts_practice?).to be(true)
      expect(host.new({ 'language_practice' => true }).sts_practice?).to be(true)
      expect([host.new({}).sts_practice?, host.new(nil).sts_practice?]).to eq([false, false])
    end
  end
end
