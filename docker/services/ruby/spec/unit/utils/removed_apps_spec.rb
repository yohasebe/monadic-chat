# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'open3'
require 'rbconfig'
require 'securerandom'
require 'tmpdir'
require_relative '../../../lib/monadic/utils/app_names'
require_relative '../../../lib/monadic/workspace'
require_relative '../../../lib/monadic/utils/websocket'
require_relative '../../../lib/monadic/utils/container_dependencies'

# A chat made with an app that was removed opens in the app that took its
# place, without the prompt it was saved with: that prompt asks for tools the
# app does not have.
RSpec.describe 'A chat of a removed app' do
  let(:names) { Monadic::Utils::AppNames }
  let(:old_prompt) { 'You are Monadic Help Assistant. ALWAYS start by using find_help_topics.' }
  let(:chat_prompt) { 'You are a friendly assistant.' }

  describe 'the names' do
    it 'reads Monadic Chat Help and Wikipedia as OpenAI Chat, which is an app' do
      %w[MonadicHelpOpenAI WikipediaOpenAI Wikipedia].each { |name| expect(names.current(name)).to eq('ChatOpenAI') }
      expect(names.with_former('ChatOpenAI')).to include('ChatPlusOpenAI', 'MonadicHelpOpenAI', 'WikipediaOpenAI', 'Wikipedia')
      defined = Dir.glob(File.expand_path('../../../apps/*/*.mdsl', __dir__)).flat_map { |f| File.read(f).scan(/^app "([^"]+)" do/) }.flatten
      expect(defined).to include('ChatOpenAI')
      expect(defined & names::REMOVED.keys).to eq([])
    end

    it 'gives the prompt of the app the chat opens as, in its parameters and system messages, for a removed app only' do
      stub_const('APPS', { 'ChatOpenAI' => double(settings: { 'initial_prompt' => chat_prompt }) })
      params = { 'initial_prompt' => old_prompt }
      messages = [{ 'role' => 'system', 'text' => old_prompt, 'html' => old_prompt },
                  { 'role' => 'user', 'text' => 'How do I install help data?' }]
      expect(names.replace_removed_prompt!('MonadicHelpOpenAI', params, messages)).to be true
      expect(params['initial_prompt']).to eq(chat_prompt)
      expect(messages.first).to include('text' => chat_prompt, 'html' => chat_prompt)
      expect(messages.last['text']).to eq('How do I install help data?')

      kept = { 'initial_prompt' => 'my own prompt' }
      own = [{ 'role' => 'system', 'text' => 'my own prompt' }]
      expect(names.replace_removed_prompt!('ChatPlusOpenAI', kept, own)).to be false
      expect(names.replace_removed_prompt!('ChatOpenAI', kept, own)).to be false
      expect(kept['initial_prompt']).to eq('my own prompt')
      expect(own.first['text']).to eq('my own prompt')
    end
  end

  describe 'opened from the history' do
    let(:dir) { Dir.mktmpdir('removed-app-history') }
    let(:store) { Monadic::History::Store.new(File.join(dir, 'history.sqlite3')) }
    let(:ids) { Monadic::Workspace::Ids }
    let(:host) do
      Class.new do
        include WebSocketHelper
        def sent
          @sent ||= []
        end

        def send_to_client(_connection, payload)
          sent << payload
        end
      end.new
    end

    around do |example|
      saved = ENV['MONADIC_HISTORY']
      ENV['MONADIC_HISTORY'] = 'true'
      example.run
    ensure
      store.close
      FileUtils.rm_rf(dir)
      saved ? ENV['MONADIC_HISTORY'] = saved : ENV.delete('MONADIC_HISTORY')
      Thread.current[:websocket_session_id] = nil
      Thread.current[:rack_session] = nil
    end

    before do
      stub_const('APPS', { 'ChatOpenAI' => double(settings: { 'initial_prompt' => chat_prompt }) })
      allow(Monadic::History::Store).to receive(:default).and_return(store)
      allow(WebSocketHelper).to receive(:send_to_session)
      allow(Monadic::Utils::ContainerDependencies).to receive(:ensure_services_async)
      allow(host).to receive(:prepare_apps_data).and_return({})
    end

    def keep(app_name, prompt)
      chat_id = ids.generate(:chat)
      payload = { 'format_version' => 1,
                  'messages' => [{ 'mid' => 's1', 'role' => 'system', 'text' => prompt, 'app_name' => app_name },
                                 { 'mid' => 'u1', 'role' => 'user', 'text' => 'Where is Help Data?', 'app_name' => app_name },
                                 { 'mid' => 'a1', 'role' => 'assistant', 'text' => 'In the Info panel.', 'app_name' => app_name }],
                  'parameters' => { 'app_name' => app_name, 'model' => 'gpt-x', 'initial_prompt' => prompt } }
      store.save(chat_id, payload, app_name: app_name)
      chat_id
    end

    def resume(chat_id)
      tab = "tab-#{SecureRandom.hex(4)}"
      session = { chat_id: ids.generate(:chat), _ws_generation: WebSocketHelper.claim_session_state(tab),
                  messages: [], parameters: {} }
      Thread.current[:websocket_session_id] = tab
      Thread.current[:rack_session] = session
      obj = { 'chat_id' => chat_id }
      host.send(:handle_ws_history_resume, nil, obj, session, host.send(:history_resume_refusal, obj, session))
      expect(host.sent.last).to include('type' => 'history_resumed', 'success' => true)
      session
    end

    it 'is listed under Chat and opens as Chat with the prompt of Chat, its messages as they were' do
      chat_id = keep('MonadicHelpOpenAI', old_prompt)
      expect(store.list(app_name: 'ChatOpenAI').map { |row| row['chat_id'] }).to include(chat_id)

      session = resume(chat_id)
      expect(session[:parameters]).to include('app_name' => 'ChatOpenAI', 'initial_prompt' => chat_prompt)
      expect(session[:messages].map { |m| [m['role'], m['text'], m['app_name']] }).to eq(
        [['system', chat_prompt, 'ChatOpenAI'], ['user', 'Where is Help Data?', 'ChatOpenAI'],
         ['assistant', 'In the Info panel.', 'ChatOpenAI']]
      )
      expect(session[:messages].to_json).not_to include('find_help_topics')
    end

    it 'keeps the prompt of a chat of a merged app' do
      session = resume(keep('ChatPlusOpenAI', 'my own prompt'))
      expect(session[:parameters]).to include('app_name' => 'ChatOpenAI', 'initial_prompt' => 'my own prompt')
      expect(session[:messages].first['text']).to eq('my own prompt')
    end
  end

  # The /load route of the app (through config.ru), booted in a child process
  # with its own HOME, as the other route specs are: the file is read and
  # staged for the tab as the tab's connection takes it.
  describe 'imported from a file' do
    def probe_script
      <<~'RUBY'
        require "rack"
        require "rack/mock_request"
        require "json"
        app, = Rack::Builder.parse_file("config.ru")
        old_prompt = "You are Monadic Help Assistant. ALWAYS start by using find_help_topics."
        load_file = lambda do |data, tab|
          body = "--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"c.json\"\r\n" \
                 "Content-Type: application/json\r\n\r\n#{data.to_json}\r\n" \
                 "--B\r\nContent-Disposition: form-data; name=\"tab_id\"\r\n\r\n#{tab}\r\n--B--\r\n"
          res = Rack::MockRequest.new(app).post("http://localhost:4567/load",
                                                input: body, "CONTENT_TYPE" => "multipart/form-data; boundary=B",
                                                "HTTP_HOST" => "localhost:4567", "HTTP_ORIGIN" => "http://localhost:4567")
          reply = JSON.parse(res.body)
          staged = WebSocketHelper.take_import(tab, reply["import_token"])
          { "reply_app" => reply["app_name"], "app" => staged[:parameters]["app_name"],
            "prompt" => staged[:parameters]["initial_prompt"],
            "messages" => staged[:messages].map { |m| [m["role"], m["text"], m["app_name"]] } }
        end
        messages = [{ "role" => "system", "text" => old_prompt }, { "role" => "user", "text" => "hello" }]
        puts JSON.generate(
          "chat_prompt" => APPS["ChatOpenAI"].settings["initial_prompt"],
          "help" => load_file.call({ "parameters" => { "app_name" => "MonadicHelpOpenAI", "initial_prompt" => old_prompt },
                                     "messages" => messages }, "tab-help"),
          "wikipedia" => load_file.call({ "header" => { "app_name" => "WikipediaOpenAI" }, "messages" => messages }, "tab-wiki"),
          "merged" => load_file.call({ "parameters" => { "app_name" => "ChatPlusOpenAI", "initial_prompt" => "my own prompt" },
                                       "messages" => [{ "role" => "system", "text" => "my own prompt" },
                                                      { "role" => "user", "text" => "hello" }] }, "tab-merged")
        )
      RUBY
    end

    it 'opens as Chat with the prompt of Chat, also from a file of the earlier privacy format, and a merged app keeps its prompt' do
      root = File.expand_path('../../..', __dir__)
      out = Dir.mktmpdir('removed-app-load') do |home|
        stdout, stderr, status = Open3.capture3({ 'HOME' => home }, RbConfig.ruby, '-e', probe_script, chdir: root)
        raise "probe failed: #{stderr.lines.last(15).join}" unless status.success?

        JSON.parse(stdout.lines.last)
      end
      chat_prompt = out['chat_prompt']
      expect(chat_prompt).to be_a(String).and(satisfy { |prompt| !prompt.empty? && !prompt.include?('find_help_topics') })
      %w[help wikipedia].each do |kind|
        expect(out[kind]).to include('reply_app' => 'ChatOpenAI', 'app' => 'ChatOpenAI', 'prompt' => chat_prompt), kind
        expect(out[kind]['messages']).to eq([['system', chat_prompt, 'ChatOpenAI'], ['user', 'hello', 'ChatOpenAI']]), kind
      end
      expect(out['merged']).to include('app' => 'ChatOpenAI', 'prompt' => 'my own prompt')
      expect(out['merged']['messages'].first[1]).to eq('my own prompt')
    end
  end
end
