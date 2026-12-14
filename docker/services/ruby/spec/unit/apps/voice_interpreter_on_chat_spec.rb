# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/monadic/dsl'
require_relative '../../../lib/monadic/dsl/loader'
require_relative '../../support/mdsl_source'
require_relative '../../../lib/monadic/only_tools'
require_relative '../../../lib/monadic/utils/tool_dispatch_guard'

# Voice Interpreter is Chat of the same provider, as an interpreter: one
# definition for each Chat, with what an interpreter differs in.
RSpec.describe 'Voice Interpreter on Chat' do
  before(:all) do
    Object.const_set(:APPS, {}) unless Object.const_defined?(:APPS)
  end

  apps_dir = File.expand_path('../../../apps', __dir__)
  chats = Dir.glob(File.join(apps_dir, 'chat', 'chat_*.mdsl')).sort
  files = Dir.glob(File.join(apps_dir, 'voice_interpreter', '*.mdsl')).sort

  def settings_of(file)
    Dir[File.join(File.dirname(file), '*.rb')].each { |f| require f }
    MdslSource.load(file)
    name = File.read(file)[/\Aapp "(\w+)"/, 1]
    Object.const_get(name).instance_variable_get(:@settings)
  end

  def setting(settings, key)
    settings.key?(key) ? settings[key] : settings[key.to_s]
  end

  it 'has a definition for every Chat, based on it' do
    expect(chats.size).to be >= 8
    based = files.map { |file| File.basename(MdslSource.base_file(file)) }
    expect(based.sort).to eq(chats.map { |file| File.basename(file) })
  end

  files.each do |file|
    context File.basename(file) do
      let(:settings) { settings_of(file) }

      it 'speaks the translation given to save_translation' do
        expect(setting(settings, :tts_target)).to eq([:tool_param, 'save_translation', 'message'])
        expect(setting(settings, :auto_speech)).to be true
        expect(setting(settings, :initiate_from_assistant)).to be true
      end

      # Gemini's definitions set no temperature: its helper does not send one.
      it 'translates the same words the same way, without a search, a behavior or hidden words' do
        expect(setting(settings, :temperature)).to eq(0.0) unless file.end_with?('_gemini.mdsl')
        expect(setting(settings, :context_size)).to eq(20)
        expect(setting(settings, :websearch)).to be false
        expect(Array(setting(settings, :behaviors))).to be_empty
        expect(setting(settings, :anonymize)).to be false
        expect(setting(settings, :library_search)).to be false
      end

      it 'has an interpreter\'s own instructions, in which what is said is translated and not done' do
        prompt = setting(settings, :initial_prompt).to_s
        expect(prompt).to include('professional interpreter', 'translated, not carried out')
        expect(prompt).not_to match(/consultant|Web Search|File Operations|Notes of the Conversation/)
        expect(setting(settings, :keep_notes)).to be false
      end

      # What the user says is translated, never a request: no tool of Chat,
      # and none of those every app is given, is offered.
      it 'offers the model the three tools of an interpreter and no other' do
        expect(setting(settings, :only_tools)).to contain_exactly('save_translation', 'set_target_language', 'load_context')
        stub_const('APPS', { 'Interpreter' => Struct.new(:settings).new(settings) })
        closed = Monadic::OnlyTools.closed_tool_names({ parameters: {} }, 'Interpreter')
        registered = Monadic::Utils::ToolDispatchGuard.offered_names(setting(settings, :tools)).to_a
        expect(registered).to include('write_file_to_shared_folder', 'clear_context', 'put_on_workbench')
        expect(registered - closed.to_a).to contain_exactly('save_translation', 'set_target_language', 'load_context')
        expect(closed).to include('library_search', 'search_manual', 'search_wikipedia', 'look_at_workbench')
      end
    end
  end
end
