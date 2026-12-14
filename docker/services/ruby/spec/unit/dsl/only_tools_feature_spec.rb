# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/monadic/only_tools'
require_relative '../../../lib/monadic/utils/tool_dispatch_guard'
require_relative '../../../lib/monadic/adapters/base_vendor_helper'
require_relative '../../../lib/monadic/utils/websocket'

# An app's `only_tools` feature: the tools its chats offer the model, by
# name. Every other tool the app has is closed.
RSpec.describe 'MonadicDSL only_tools feature' do
  def app_with(name, *only, &tools)
    tools ||= proc do
      define_tool 'keep_this', 'Kept' do
        parameter :text, 'string', 'A text', required: true
      end
      define_tool 'leave_this', 'Left out' do
        parameter :text, 'string', 'A text', required: true
      end
    end
    MonadicDSL.app(name) do
      description 'x'
      llm { provider 'openai' }
      features { only_tools(*only) } unless only.empty?
      tools(&tools)
    end
  end

  def registered(state)
    stub_const('APPS', { state.name => Struct.new(:settings).new(state.settings.merge(state.features)) })
    state.name
  end

  let(:session) { { parameters: {} } }

  it 'keeps the names given, as texts, once' do
    state = app_with('OnlyToolsNamed', :keep_this, 'keep_this')
    expect(state.features[:only_tools]).to eq(['keep_this'])
  end

  it 'refuses a name that is not a tool of the app' do
    expect { app_with('OnlyToolsUnknown', 'keep_that') }
      .to raise_error(MonadicDSL::ConfigurationError, /only_tools names 'keep_that'/)
  end

  it 'takes the name of a tool every app is given' do
    state = MonadicDSL.app('OnlyToolsGiven') do
      description 'x'
      llm { provider 'openai' }
      features { only_tools 'write_file_to_shared_folder' }
    end
    expect(state.features[:only_tools]).to eq(['write_file_to_shared_folder'])
  end

  it 'refuses a statement that names no tool' do
    expect do
      MonadicDSL.app('OnlyToolsEmpty') do
        description 'x'
        llm { provider 'openai' }
        features { only_tools [] }
      end
    end.to raise_error(MonadicDSL::ConfigurationError, /only_tools names no tool/)
  end

  it 'closes every other tool of the app: its own, the shared ones and those every app is given' do
    app = registered(app_with('OnlyToolsClosing', 'keep_this'))
    closed = Monadic::OnlyTools.closed_tool_names(session, app)
    expect(closed).to include('leave_this', 'write_file_to_shared_folder', 'read_file_from_shared_folder',
                              'clear_context', 'put_on_workbench', 'library_search', 'search_manual')
    expect(closed).not_to include('keep_this')
  end

  it 'is read by the one set of closed tools, for the app of the session too' do
    app = registered(app_with('OnlyToolsOneSet', 'keep_this'))
    by_app = Monadic::Utils::ProgressiveToolManager.closed_tool_names(session, app: app)
    by_session = Monadic::Utils::ProgressiveToolManager.closed_tool_names({ parameters: { 'app_name' => app } })
    expect(by_app).to include('leave_this', 'write_file_to_shared_folder')
    expect(by_app).not_to include('keep_this')
    expect(by_session).to include('leave_this')
    expect(by_session).not_to include('keep_this')
  end

  it 'refuses a call of a tool that is not named, even one a request listed' do
    app = registered(app_with('OnlyToolsRefusing', 'keep_this'))
    guard = Monadic::Utils::ToolDispatchGuard
    guard.record!(session, app, [{ 'name' => 'keep_this' }, { 'name' => 'leave_this' }, { 'name' => 'write_file_to_shared_folder' }])
    expect(guard.refusal(session, app, 'keep_this')).to be_nil
    expect(guard.refusal(session, app, 'leave_this')).to include('Unknown tool')
    expect(guard.refusal(session, app, 'write_file_to_shared_folder')).to include('Unknown tool')
  ensure
    Thread.current[Monadic::Utils::ToolDispatchGuard::STORE_KEY] = nil
  end

  # The request as it is sent: a tool the closed set does not know (a
  # provider's own, added on any path) is not in it either.
  it 'leaves in the request the tools named and no other, a provider\'s own included' do
    app = registered(app_with('OnlyToolsRequest', 'keep_this'))
    body = { 'tool_choice' => 'auto', 'tools' => [
      { 'type' => 'function', 'function' => { 'name' => 'keep_this' } },
      { 'type' => 'function', 'function' => { 'name' => 'not_known_anywhere' } },
      { 'type' => 'code_execution_20250825', 'name' => 'code_execution' },
      { 'type' => 'web_search' },
      { 'google_search' => {} }
    ] }
    Class.new { include BaseVendorHelper }.new.send(:offer_tools!, body, session, app, provider: 'openai', model: nil)
    expect(body['tools']).to eq([{ 'type' => 'function', 'function' => { 'name' => 'keep_this' } }])
    expect(Monadic::Utils::ToolDispatchGuard.refusal(session, app, 'not_known_anywhere')).to include('Unknown tool')
    expect(Monadic::Utils::ToolDispatchGuard.refusal(session, app, 'keep_this')).to be_nil
  ensure
    Thread.current[Monadic::Utils::ToolDispatchGuard::STORE_KEY] = nil
  end

  it 'sends no tools, and no choice among them, when none of the request is named' do
    app = registered(app_with('OnlyToolsNoneLeft', 'keep_this'))
    body = { 'tool_choice' => 'auto', 'tools' => [{ 'type' => 'web_search' }, { 'google_search' => {} }] }
    Class.new { include BaseVendorHelper }.new.send(:offer_tools!, body, session, app, provider: 'openai', model: nil)
    expect(body).not_to include('tools', 'tool_choice')
  ensure
    Thread.current[Monadic::Utils::ToolDispatchGuard::STORE_KEY] = nil
  end

  it 'gives a live conversation none of its own tools, and no search of the provider\'s' do
    app = registered(app_with('OnlyToolsLive', 'keep_this'))
    allow(Monadic::WebSearchSetting).to receive(:on?).and_return(true)
    live = { parameters: { 'app_name' => app } }
    host = Class.new { include WebSocketHelper }.new.tap { |h| h.define_singleton_method(:session) { live } }
    %w[openai gemini xai].each do |provider|
      state = { provider: provider, tools_enabled: true }
      expect(host.sts_available_tools(state)).to be_empty
      expect(host.sts_provider_search_tools(state)).to be_empty
    end
  end

  it 'leaves a live conversation its tools and its search in an app that does not name its tools' do
    app = registered(app_with('OnlyToolsLiveNone'))
    allow(Monadic::WebSearchSetting).to receive(:on?).and_return(true)
    live = { parameters: { 'app_name' => app } }
    host = Class.new { include WebSocketHelper }.new.tap { |h| h.define_singleton_method(:session) { live } }
    expect(host.sts_available_tools({ provider: 'gemini', tools_enabled: true }).map(&:first)).to include('get_current_time')
    expect(host.sts_provider_search_tools({ provider: 'gemini', tools_enabled: true })).to eq([{ google_search: {} }])
  end

  it 'lets no request open a tool that is not named' do
    app = registered(app_with('OnlyToolsOpening', 'keep_this'))
    manager = Monadic::Utils::ProgressiveToolManager
    settings = { progressive_tools: { conditional: [{ name: 'leave_this' }, { name: 'keep_this' }] } }
    opened = ->(name) { manager.unlock_request(session: session, app_name: app, app_settings: settings, request_key: name) }
    expect(opened.call('leave_this')).to be_empty
    expect(opened.call('keep_this')).to eq(['keep_this'])
  end

  it 'closes nothing in an app that does not name its tools' do
    app = registered(app_with('OnlyToolsNone'))
    expect(Monadic::OnlyTools.named(app)).to be_nil
    expect(Monadic::OnlyTools.closed_tool_names(session, app)).to be_empty
  end
end
