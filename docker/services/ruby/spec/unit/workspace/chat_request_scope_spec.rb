# frozen_string_literal: true

require 'spec_helper'
require 'stringio'
require 'rack'
require_relative '../../../lib/monadic/workspace'
require_relative '../../../lib/monadic/workspace/chat_request_scope'

# The chat a page's request is for, fixed from its tab before its body is
# read: an unknown tab's upload is refused.
RSpec.describe Monadic::Workspace::ChatRequestScope do
  let(:tabs) { {} }
  let(:states) { {} }
  let(:reached) { [] }

  def chat
    { chat_id: Monadic::Workspace::Ids.generate(:chat), messages: [], parameters: {} }
  end

  # A body that fails the test when anything reads it.
  class UnreadBody
    def read(*) = raise('the body was read')
    def gets(*) = raise('the body was read')
    def each = raise('the body was read')
    def rewind = nil
  end

  def scope_for(app)
    described_class.new(app, paths: ['/attachments', '/document'],
                             session_lookup: ->(id) { tabs[id] }, state_lookup: ->(id) { states[id] })
  end

  let(:reading) do
    scope_for(lambda do |env|
      reached << env['PATH_INFO']
      env['rack.input'].read
      [200, {}, ['ok']]
    end)
  end

  def post(path, tab_id:, input: UnreadBody.new, to: reading, method: 'POST')
    query = tab_id ? "tab_id=#{tab_id}" : ''
    to.call('REQUEST_METHOD' => method, 'PATH_INFO' => path, 'QUERY_STRING' => query, 'rack.input' => input)
  end

  it "lets through a request that names no tab (a program's, not a chat's)" do
    expect(post('/document', tab_id: nil, input: StringIO.new('file')).first).to eq(200)
    expect(reached).to eq(['/document'])
  end

  it 'refuses an upload naming a tab it does not know, before its body is read' do
    status, _headers, body = post('/document', tab_id: 'tab-gone')
    expect(status).to eq(409)
    expect(JSON.parse(body.first)).to include('reason' => 'tab_unknown')
    expect(reached).to be_empty
  end

  it 'lets through a request of an unknown tab to a path that makes no files' do
    expect(post('/other', tab_id: 'tab-gone', input: StringIO.new('x')).first).to eq(200)
    expect(reached).to eq(['/other'])
  end

  it "takes a known tab's upload, and other requests" do
    tabs['tab-n'] = chat
    expect(post('/attachments', tab_id: 'tab-n', input: StringIO.new('file')).first).to eq(200)
    expect(post('/other', tab_id: nil, input: StringIO.new('x')).first).to eq(200)
    expect(reached).to eq(['/attachments', '/other'])
  end

  it 'takes the upload of a tab that is away, known by its saved state' do
    states['tab-away'] = { chat_id: chat[:chat_id], chat_state: {} }
    expect(post('/document', tab_id: 'tab-away', input: StringIO.new('file')).first).to eq(200)
    expect(reached).to eq(['/document'])
  end

  it 'is in front of everything that reads a body' do
    config = File.read(File.expand_path('../../../config.ru', __dir__))
    scope_at = config.index('use Monadic::Workspace::ChatRequestScope')
    expect(scope_at).not_to be_nil
    ['use Rack::TempfileReaper', 'use Monadic::Workspace::UploadContext', 'use Monadic::Workspace::UploadLimit',
     'use Rack::Session::CappedPool'].each do |later|
      expect(config.index(later)).to be > scope_at
    end
    %w[AttachmentRoutes::PATH /fetch_webpage].each do |path|
      expect(config[scope_at, 400]).to include(path)
    end
  end
end
