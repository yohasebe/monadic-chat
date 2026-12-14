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

  # Chat offers no behaviors where the provider's model does not yet keep to
  # them; an app based on such a Chat offers the one it works by.
  it 'is declared by Chat for the providers that offer all three, and there an app based on Chat names the one its chats begin with or offers none' do
    apps = File.expand_path('../../../apps', __dir__)
    files = Dir.glob(File.join(apps, '**', '*.mdsl'))
    without = ->(file) { File.basename(file).match?(/_(grok|mistral)\.mdsl\z/) }
    declaring = files.select { |file| File.read(file).match?(/^\s*behaviors\s+"/) }
    chats = Dir.glob(File.join(apps, 'chat', 'chat_*.mdsl'))
    expect(chats.size).to be >= 8
    expect(chats.count(&without)).to eq(2)
    expect(declaring.reject(&without).sort).to eq(chats.reject(&without).sort)
    expect(chats.reject(&without).map { |file| File.read(file)[/^\s*behaviors\s+(.*)$/, 1] }.uniq).to eq(['"iteration", "accumulation", "facilitation"'])

    based = files.select { |file| File.read(file).match?(/^\s*based_on\s/) }
    expect(based.count { |file| !without.call(file) }).to be >= 30
    expect(based.reject(&without).map { |file| File.read(file) }).to all(match(/^\s*behavior\s+"/).or(match(/^\s*behaviors\s+false$/)))
  end

  it 'is declared one at a time by the apps based on a Chat that declares none' do
    apps = File.expand_path('../../../apps', __dir__)
    files = Dir.glob(File.join(apps, '**', '*_{grok,mistral}.mdsl'))
    expect(files.select { |file| File.basename(file).start_with?('chat_') }.map { |file| File.read(file) }).to all(satisfy { |text| !text.match?(/^\s*behaviors\s/) })
    working = files.select { |file| File.read(file).match?(/^\s*based_on\s/) && !File.read(file).match?(/^\s*behaviors\s+false$/) }
    expect(working.size).to be >= 10
    expect(working.map { |file| File.read(file).scan(/^\s*behaviors\s+(.*)$/).flatten }).to all(match([a_string_matching(/\A"(iteration|accumulation|facilitation)"\z/)]))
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
