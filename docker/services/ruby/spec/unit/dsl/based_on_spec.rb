# frozen_string_literal: true

require 'spec_helper'

# `based_on`: an app defined as another app with something changed.
RSpec.describe 'MonadicDSL based_on' do
  def tool_names(state)
    MonadicDSL.tool_entries(state.settings[:tools]).map { |tool| MonadicDSL.tool_name_of(tool) }
  end

  before do
    MonadicDSL.app('BasedOnBase') do
      description 'the base'
      icon 'comment'
      display_name 'Base'
      system_prompt "You are the base.\n"
      llm { provider 'openai' }
      features do
        behaviors 'iteration', 'accumulation'
        easy_submit false
      end
      reachable_skills :mermaid
    end
  end

  let(:derived) do
    MonadicDSL.app('BasedOnDerived') do
      based_on 'BasedOnBase'
      description 'the derived'
      display_name 'Derived'
      prompt_addition 'Ask for the style first.'
      features { behavior 'iteration' }
    end
  end

  it 'keeps the settings, features and tools of the app it names' do
    base = MonadicDSL.app('BasedOnSame') { based_on 'BasedOnBase' }
    expect(derived.features).to include(easy_submit: false)
    expect(tool_names(derived) - ['write_section']).to eq(tool_names(base))
    expect(derived.ui[:icon]).to eq(base.ui[:icon])
  end

  it 'keeps its own name, and takes what it writes afterwards' do
    expect(derived.name).to eq('BasedOnDerived')
    expect(derived.settings[:display_name]).to eq('Derived')
    expect(derived.ui[:description]).to eq('the derived')
    expect(MonadicDSL.app('BasedOnUnnamed') { based_on 'BasedOnBase' }.settings[:display_name]).to eq('BasedOnUnnamed')
  end

  it 'takes no way of working from the app it names, and has its own' do
    expect(derived.features[:behavior]).to eq('iteration')
    expect(derived.features).not_to have_key(:behaviors)
    plain = MonadicDSL.app('BasedOnNoBehavior') { based_on 'BasedOnBase' }
    expect(plain.features.keys).not_to include(:behaviors, :behavior)
    expect(tool_names(plain)).not_to include('write_section')
  end

  it 'does not take the behavior an app always works by' do
    fixed = derived.name
    again = MonadicDSL.app('BasedOnFixed') { based_on fixed }
    expect(again.features.keys).not_to include(:behaviors, :behavior)
  end

  it 'adds its text after the system prompt of the app it names' do
    expect(derived.prompts[:initial]).to eq("You are the base.\n\nAsk for the style first.\n")
  end

  it 'adds the tools it defines to the tools of the app it names' do
    base = MonadicDSL.app('BasedOnPlain') { based_on 'BasedOnBase' }
    with_own = MonadicDSL.app('BasedOnAdding') do
      based_on 'BasedOnBase'
      tools do
        define_tool 'count_words', 'Count the words of a text' do
          parameter :text, 'string', 'The text', required: true
        end
      end
    end
    expect(tool_names(with_own)).to match_array(tool_names(base) + ['count_words'])
    expect(with_own.settings[:progressive_tools][:all_tool_names]).to include('count_words', *tool_names(base))
  end

  it 'adds the modules it includes to those of the app it names' do
    MonadicDSL.app('BasedOnWithModule') do
      description 'a base that includes a module'
      icon 'comment'
      system_prompt "You are the base.\n"
      llm { provider 'openai' }
      include_modules 'Comparable'
    end
    adding = MonadicDSL.app('BasedOnAddingModule') do
      based_on 'BasedOnWithModule'
      include_modules 'Kernel'
    end
    expect(adding.settings[:include_modules]).to eq(%w[Comparable Kernel])
  end

  it 'refuses based_on after other statements' do
    expect do
      MonadicDSL.app('BasedOnLate') do
        description 'x'
        based_on 'BasedOnBase'
      end
    end.to raise_error(MonadicDSL::ConfigurationError, /comes first/)
  end

  it 'refuses an addition with no system prompt to add to' do
    expect do
      MonadicDSL.app('BasedOnNothing') do
        llm { provider 'openai' }
        prompt_addition 'x'
      end
    end.to raise_error(MonadicDSL::ConfigurationError, /prompt_addition/)
  end

  it 'defines an app once the app it names is defined' do
    waiting = MonadicDSL.app('BasedOnEarly') do
      based_on 'BasedOnLater'
      display_name 'Early'
    end
    expect(waiting).to be_nil
    expect(MonadicDSL.waiting_apps).to include(%w[BasedOnEarly BasedOnLater])
    expect(Object.const_defined?(:BasedOnEarly)).to be(false)

    MonadicDSL.app('BasedOnLater') do
      description 'x'
      system_prompt 'Later.'
      llm { provider 'openai' }
    end
    expect(MonadicDSL.waiting_apps).not_to include(%w[BasedOnEarly BasedOnLater])
    expect(BasedOnEarly.instance_variable_get(:@settings)).to include(display_name: 'Early', initial_prompt: 'Later.')
  end
end
