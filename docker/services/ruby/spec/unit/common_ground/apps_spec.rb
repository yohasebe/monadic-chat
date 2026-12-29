# frozen_string_literal: true

require 'spec_helper'
require 'yaml'
require_relative '../../../lib/monadic/dsl'

# Which apps keep what a chat agreed on, read from their definitions.
RSpec.describe 'Apps that keep what a chat agreed on' do
  root = File.expand_path('../../../apps', __dir__)
  declared = Dir.glob("#{root}/**/*.mdsl").select { |file| File.read(file).match?(/^\s*common_ground true/) }

  it 'are Chat with each provider, and no other' do
    expect(declared.sort).to eq Dir.glob("#{root}/chat/*.mdsl").sort
  end

  # A tool on this list gives the AI no text but the server's own. Every
  # other tool of Chat, a new one too, counts as something read.
  it 'have only these tools that leave what the user asked for as it is' do
    offered = YAML.load_file(File.expand_path('../../fixtures/desk_snapshot.yml', __dir__), aliases: true)
                  .select { |name, _| name.match?(/\AChat[A-Z]/) }.values.flat_map { |app| app['tools'] }.uniq
    quiet = %w[clear_context remove_from_context request_tool set_conversation_notes update_common_ground]
    expect(Monadic::CommonGround::Reply::OWN_WORDS).to match_array(quiet)
    expect(quiet - offered).to be_empty
  end

  def define(name, &block)
    MonadicDSL.app(name, &block)
  end

  it 'do not pass it on to an app based on them' do
    names = lambda do |state|
      tools = state.settings[:tools]
      JSON.generate(tools).scan('update_common_ground').size
    end
    base = define('CommonGroundBase') { llm { provider 'openai' }; system_prompt 'Hello.'; features { common_ground true } }
    child = define('CommonGroundChild') { based_on 'CommonGroundBase' }
    expect([names.call(base).positive?, names.call(child)]).to eq [true, 0]
    expect(child.features).not_to include(:common_ground)
  end
end
