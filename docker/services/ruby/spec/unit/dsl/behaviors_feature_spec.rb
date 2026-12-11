# frozen_string_literal: true

require 'spec_helper'

# An app's `behaviors` feature: the ways of working its chats can be
# switched to. An app that offers one gets the tools it calls.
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
    end.to raise_error(MonadicDSL::ConfigurationError, /behaviors has no 'drafts'/)
  end

  it 'refuses an app that also names a work_screen mode' do
    expect do
      MonadicDSL.app('BehaviorsAndMode') do
        description 'x'
        llm { provider 'openai' }
        features do
          work_screen 'drafts'
          behaviors 'iteration'
        end
      end
    end.to raise_error(MonadicDSL::ConfigurationError, /work_screen/)
  end

  it 'is offered by Chat on OpenAI and by no other app' do
    apps = File.expand_path('../../../apps', __dir__)
    offering = Dir.glob(File.join(apps, '**', '*.mdsl')).select { |file| File.read(file).match?(/^\s*behaviors\s/) }
    expect(offering.map { |file| File.basename(file) }).to eq(['chat_openai.mdsl'])
  end
end
