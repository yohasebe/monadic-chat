# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../lib/monadic/utils/websocket'

# The apps are sent when a page connects, before the page says its language.
RSpec.describe 'The language of the app descriptions sent to a page' do
  let(:host) { Class.new { include WebSocketHelper }.new }

  def description(parameters, asked = nil)
    host.prepare_apps_data(asked, session: { parameters: parameters }).dig('One', 'description')
  end

  before do
    stub_const('APPS', { 'One' => double(settings: { 'provider' => 'openai',
                                                     'description' => { 'en' => 'English', 'ja' => 'Japanese', 'fr' => 'French' } }) })
    allow(ENV).to receive(:[]).and_call_original
  end

  def set_in_the_app(language)
    allow(ENV).to receive(:[]).with('UI_LANGUAGE').and_return(language)
  end

  it 'is the one set in the application until the page says its own' do
    set_in_the_app('ja')
    expect(description({})).to eq('Japanese')
    expect(description({ 'ui_language' => 'fr' })).to eq('French')
    expect(description({ 'ui_language' => 'fr' }, 'en')).to eq('English')
  end

  it 'is English when none is set, or the app has no words in it' do
    [nil, '', 'ko'].each do |language|
      set_in_the_app(language)
      expect(description({})).to eq('English')
    end
  end
end
