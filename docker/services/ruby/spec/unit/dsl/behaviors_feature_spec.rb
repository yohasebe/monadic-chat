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

  it 'is declared by Chat on OpenAI, and by the apps based on a Chat that declares none' do
    apps = File.expand_path('../../../apps', __dir__)
    declaring = Dir.glob(File.join(apps, '**', '*.mdsl')).select { |file| File.read(file).match?(/^\s*behaviors\s+"/) }
    based = declaring.select { |file| File.read(file).match?(/^\s*based_on\s/) }
    expect((declaring - based).map { |file| File.basename(file) }).to eq(['chat_openai.mdsl'])
    expect(based.map { |file| File.basename(file) }).to all(start_with('mail_composer_').or(start_with('translate_')).or(start_with('novel_writer_')).or(start_with('math_tutor_')).or(start_with('coding_assistant_')))
  end

  it 'offers none in an app that says false, whatever was declared before' do
    state = MonadicDSL.app('BehaviorsNone') do
      description 'x'
      llm { provider 'openai' }
      features do
        behaviors 'iteration', 'accumulation'
        behaviors false
      end
    end
    expect(state.features[:behaviors]).to eq([])
    expect(state.settings[:tools].to_s).not_to include('write_section')
  end

  it 'takes a behavior the app offers as the one its chats begin with' do
    state = MonadicDSL.app('BehaviorsBeginning') do
      description 'x'
      llm { provider 'openai' }
      features do
        behaviors 'iteration', 'accumulation'
        behavior 'accumulation'
      end
    end
    expect(state.features[:behavior]).to eq('accumulation')
  end

  it 'refuses a beginning behavior the app does not offer' do
    expect do
      MonadicDSL.app('BehaviorsBeginningOther') do
        description 'x'
        llm { provider 'openai' }
        features do
          behaviors 'iteration'
          behavior 'accumulation'
        end
      end
    end.to raise_error(MonadicDSL::ConfigurationError, /behavior 'accumulation'/)
  end
end
