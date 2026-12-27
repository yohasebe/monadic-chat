# frozen_string_literal: true

require 'spec_helper'

# An app's `behaviors` feature, the ways of working the user can choose
# from, and `behavior`, the one its chats always work by. An app with either
# gets the tools it calls.
RSpec.describe 'MonadicDSL behaviors feature' do
  def groups_of(state)
    Array(state.settings[:imported_tool_groups]).map { |g| g[:name] }
  end

  it 'gives an app that offers iteration the documents tools, once' do
    state = MonadicDSL.app('BehaviorsIteration') do
      description 'x'
      llm { provider 'openai' }
      features { behaviors 'iteration' }
    end
    expect(state.features[:behaviors]).to eq(['iteration'])
    expect(groups_of(state).count(:documents)).to eq(1)
  end

  it 'gives an app that offers every behavior the documents tools, once' do
    state = MonadicDSL.app('BehaviorsAll') do
      description 'x'
      llm { provider 'openai' }
      features { behaviors(*Monadic::Behaviors::KNOWN) }
    end
    expect(state.features[:behaviors]).to eq(Monadic::Behaviors::KNOWN)
    expect(groups_of(state).count(:documents)).to eq(1)
  end

  it 'can be offered by an app that hides words' do
    state = MonadicDSL.app('BehaviorsAnonymize') do
      description 'x'
      llm { provider 'openai' }
      features do
        anonymize true
        behaviors 'iteration'
      end
    end
    expect(state.features[:anonymize]).to be(true)
    expect(state.features[:behaviors]).to eq(['iteration'])
  end

  it 'refuses a name that is not a behavior' do
    expect do
      MonadicDSL.app('BehaviorsUnknown') do
        description 'x'
        llm { provider 'openai' }
        features { behaviors 'drafts' }
      end
    end.to raise_error(MonadicDSL::ConfigurationError, /no behavior is named 'drafts'/)
  end

  it 'takes the one way the chats of an app always work, with its tools' do
    state = MonadicDSL.app('BehaviorFixed') do
      description 'x'
      llm { provider 'openai' }
      features { behavior 'accumulation' }
    end
    expect(state.features[:behavior]).to eq('accumulation')
    expect(Array(state.features[:behaviors])).to be_empty
    expect(groups_of(state).count(:documents)).to eq(1)
  end

  it 'gives an app that names neither no documents tools' do
    state = MonadicDSL.app('BehaviorNeither') do
      description 'x'
      llm { provider 'openai' }
    end
    expect(groups_of(state)).not_to include(:documents)
  end

  it 'imports the documents tools once for an app that imports them itself' do
    state = MonadicDSL.app('BehaviorOwnImport') do
      description 'x'
      llm { provider 'openai' }
      features { behavior 'iteration' }
      tools { import_shared_tools :documents, visibility: 'always' }
    end
    expect(groups_of(state).count(:documents)).to eq(1)
  end

  it 'refuses a fixed behavior that is not one, more than one, or one beside a choice' do
    { ['drafts'] => /no behavior is named 'drafts'/, [%w[iteration accumulation]] => /one of the two/ }.each do |given, message|
      expect do
        MonadicDSL.app('BehaviorRefused') do
          description 'x'
          llm { provider 'openai' }
          features { behavior(*given) }
        end
      end.to raise_error(MonadicDSL::ConfigurationError, message)
    end
    expect do
      MonadicDSL.app('BehaviorBoth') do
        description 'x'
        llm { provider 'openai' }
        features do
          behaviors 'iteration', 'accumulation'
          behavior 'accumulation'
        end
      end
    end.to raise_error(MonadicDSL::ConfigurationError, /one of the two/)
  end

  describe 'the built-in apps' do
    before(:all) { TestAppLoader.load_all_apps }

    def ways
      MonadicApp.subclasses.filter_map do |klass|
        settings = klass.instance_variable_get(:@settings) or next
        app = (settings[:app_name] || settings['app_name']).to_s
        [klass.name.to_s, app, Array(settings[:behaviors] || settings['behaviors']), settings[:behavior] || settings['behavior']]
      end
    end

    it 'let the user choose in Chat, with every provider, and nowhere else' do
      chats = Dir.glob(File.expand_path('../../../apps/chat/chat_*.mdsl', __dir__))
                 .map { |file| File.read(file)[/^app\s+"(\w+)"/, 1] }
      expect(chats.size).to be >= 8
      choosing = ways.select { |name, _, offered, _| offered.any? && !name.start_with?('Behavior', 'BasedOn') }
      expect(choosing.map(&:first)).to match_array(chats)
      offered = choosing.to_h { |name, _, behaviors, _| [name, behaviors] }
      expect(offered.delete('ChatGrok')).to eq(%w[accumulation facilitation])
      expect(offered.values).to all(eq(Monadic::Behaviors::KNOWN))
    end

    it 'work by one behavior where they grow a document, and by none elsewhere' do
      fixed = { 'mail_composer' => 'iteration', 'translate' => 'iteration', 'coding_assistant' => 'iteration',
                'novel_writer' => 'accumulation', 'math_tutor' => 'facilitation' }
      by_class = ways.to_h { |name, _, _, behavior| [name, behavior] }
      Dir.glob(File.expand_path('../../../apps/*/*.mdsl', __dir__)).each do |file|
        name = File.read(file)[/^app\s+["']([^"']+)["']/, 1].gsub(/\s+/, '')
        expect(by_class).to have_key(name), name
        way = fixed[File.basename(File.dirname(file))]
        way = nil if way == 'iteration' && name.end_with?('Grok')
        expect(by_class[name]).to eq(way), name
      end
    end
  end
end
