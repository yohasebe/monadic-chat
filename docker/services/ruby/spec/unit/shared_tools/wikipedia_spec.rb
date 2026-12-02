# frozen_string_literal: true

require 'spec_helper'
require 'socket'
require_relative '../../../lib/monadic/shared_tools/wikipedia'
require_relative '../../../lib/monadic/utils/privacy/taint'

# Wikipedia for the AI. No request leaves the machine: the request is
# stubbed, or goes to a server of this spec on this machine.
RSpec.describe MonadicSharedTools::Wikipedia do
  let(:host) { Object.new.extend(described_class::Tools) }
  let(:sent) { [] }

  def answer(code, body = '', headers = {})
    described_class::Answer.new(code.to_s, headers.transform_keys(&:downcase), body.b, false)
  end

  # Each request answered by the next of answers; the URIs asked for kept in sent.
  def answering(*answers)
    allow(described_class).to receive(:request) do |uri, _deadline|
      sent << uri
      answers.shift || raise('no more answers')
    end
  end

  def search_body
    JSON.generate(pages: [{ title: 'Ada Lovelace', key: 'Ada_Lovelace', description: 'Mathematician',
                            excerpt: '<span class="searchmatch">Ada</span> Lovelace &amp; Babbage' }])
  end

  describe 'search_wikipedia' do
    it 'asks the language Wikipedia with the query encoded and returns articles with addresses made here' do
      answering(answer(200, search_body))
      result = host.search_wikipedia(query: 'a&b=c d/#?', language: 'de')

      uri = sent.first
      expect([uri.scheme, uri.host, uri.port, uri.path]).to eq(['https', 'de.wikipedia.org', 443, '/w/rest.php/v1/search/page'])
      expect(URI.decode_www_form(uri.query)).to eq([%w[q a&b=c\ d/#?], %w[limit 5]])
      expect(result).to eq(language: 'de', results: [{ title: 'Ada Lovelace', description: 'Mathematician',
                                                       excerpt: 'Ada Lovelace & Babbage',
                                                       url: 'https://de.wikipedia.org/wiki/Ada_Lovelace' }])
    end

    it 'takes only a language code, and asks nothing otherwise' do
      answering(answer(200, search_body), answer(200, search_body))
      expect(host.search_wikipedia(query: 'x', language: ' JA ')).to include(language: 'ja')
      expect(host.search_wikipedia(query: 'x', language: 'zh-yue')).to include(language: 'zh-yue')
      expect(sent.map(&:host)).to eq(%w[ja.wikipedia.org zh-yue.wikipedia.org])

      ['en.evil.example', 'en/../../x', 'evil.example/', 'en@evil', 'e', 'en:443', 'en#', 'abcdefghijklmnopq-x',
       "en\nHost: x", 'en.wikipedia.org'].each do |language|
        expect(host.search_wikipedia(query: 'x', language: language)).to eq(described_class::BAD_LANGUAGE)
      end
      expect(sent.size).to eq(2)
    end
  end

  describe 'read_wikipedia_article' do
    let(:html) do
      <<~HTML
        <html><head><title>Ada</title><style>.x{}</style></head><body>
        <table class="infobox"><tr><td>INFOBOX</td></tr></table>
        <p>Ada was a mathematician.<sup class="reference">[1]</sup></p>
        <h2>Work<span class="mw-editsection">edit</span></h2><p>She wrote notes.</p>
        <ol class="references"><li>REFERENCE</li></ol><script>SCRIPT</script>
        </body></html>
      HTML
    end

    it 'reads the article text from the page endpoint, with the title encoded' do
      answering(answer(200, html))
      result = host.read_wikipedia_article(title: 'AC/DC?x#y z', language: 'en')

      expect(sent.first.to_s).to eq('https://en.wikipedia.org/w/rest.php/v1/page/AC%2FDC%3Fx%23y_z/html')
      expect(result).to include(title: 'AC/DC?x#y z', url: 'https://en.wikipedia.org/wiki/AC%2FDC%3Fx%23y_z', next_offset: nil)
      expect(result[:text]).to eq("Ada was a mathematician.\n\n## Work\nShe wrote notes.")
    end

    it 'gives the text a part at a time' do
      answering(answer(200, "<p>#{'w ' * 9000}</p>"), answer(200, "<p>#{'w ' * 9000}</p>"))
      first = host.read_wikipedia_article(title: 'Long')
      expect(first[:text].length).to eq(described_class::ARTICLE_CHARS)
      rest = host.read_wikipedia_article(title: 'Long', offset: first[:next_offset])
      expect(rest[:next_offset]).to be_nil
      expect(first[:text].length + rest[:text].length).to eq(17_999)
    end

    it 'follows a redirect on the same Wikipedia only' do
      answering(answer(307, '', 'Location' => '/w/rest.php/v1/page/Ada_Lovelace/html'), answer(200, '<p>Text</p>'))
      expect(host.read_wikipedia_article(title: 'Ada')[:text]).to eq('Text')
      expect(sent.map(&:to_s)).to eq(['https://en.wikipedia.org/w/rest.php/v1/page/Ada/html',
                                      'https://en.wikipedia.org/w/rest.php/v1/page/Ada_Lovelace/html'])
    end

    ['https://evil.example/w/x', 'http://en.wikipedia.org/w/x', 'https://de.wikipedia.org/w/x',
     'https://en.wikipedia.org.evil.example/w/x', 'https://user@en.wikipedia.org/w/x', 'https://en.wikipedia.org:8443/w/x',
     '//evil.example/x'].each do |location|
      it "follows no redirect to #{location}" do
        answering(answer(302, '', 'Location' => location), answer(200, '<p>OFF SITE</p>'))
        result = host.read_wikipedia_article(title: 'Ada')
        expect(result).to have_key(:error)
        expect(result.to_json).not_to include('OFF SITE', 'evil', location)
        expect(sent.size).to eq(1)
      end
    end

    it 'stops after a few redirects' do
      answering(*Array.new(5) { answer(301, '', 'Location' => '/w/rest.php/v1/page/Loop/html') })
      expect(host.read_wikipedia_article(title: 'Loop')).to eq(error: 'Wikipedia redirected too many times.')
      expect(sent.size).to eq(described_class::REDIRECTS + 1)
    end
  end

  describe 'errors' do
    it 'say the status only: not the address, not the body' do
      answering(answer(404, 'NOT FOUND BODY /w/rest.php'))
      result = host.read_wikipedia_article(title: 'Missing')
      expect(result).to eq(error: 'Wikipedia answered with status 404.', status: 404)
    end

    it 'say nothing of an exception' do
      allow(described_class).to receive(:request).and_raise(SocketError, 'getaddrinfo https://en.wikipedia.org/w/rest.php?q=secret')
      expect(host.search_wikipedia(query: 'secret')).to eq(error: 'Wikipedia could not be reached.')
      allow(described_class).to receive(:request).and_raise(Net::ReadTimeout)
      expect(host.search_wikipedia(query: 'secret')).to eq(error: 'Wikipedia did not answer in time.')
      allow(described_class).to receive(:request).and_raise(Monadic::Utils::PublicAddress::Refused, 'en.wikipedia.org 10.0.0.1')
      expect(host.search_wikipedia(query: 'secret')).to eq(error: 'Wikipedia could not be reached.')
    end

    it 'wait once for a short Retry-After of a 429, and then say the limit' do
      allow(described_class).to receive(:pause)
      answering(answer(429, '', 'Retry-After' => '2'), answer(200, search_body))
      expect(host.search_wikipedia(query: 'Ada')[:results].size).to eq(1)
      expect(described_class).to have_received(:pause).with(2).once

      answering(answer(429, '', 'Retry-After' => '1'), answer(429, '', 'Retry-After' => '1'))
      expect(host.search_wikipedia(query: 'Ada')).to eq(error: 'Wikipedia limits requests now; try again later.', status: 429)

      answering(answer(429, '', 'Retry-After' => '600'))
      expect(host.search_wikipedia(query: 'Ada')).to include(status: 429)
      expect(described_class).to have_received(:pause).twice
    end
  end

  describe 'the connection' do
    # A server on this machine that answers once with body, keeping the request it read.
    def serve(body, received)
      server = TCPServer.new('127.0.0.1', 0)
      Thread.new do
        client = server.accept
        received << client.readpartial(4096)
        client.write("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: #{body.bytesize}\r\n\r\n")
        client.write(body)
      rescue IOError, SystemCallError
        nil
      ensure
        client&.close
        server.close
      end
      server.addr[1]
    end

    def fetch(port)
      described_class.http_get(URI("http://local.test:#{port}/w/x"), described_class.now + 10, '127.0.0.1')
    end

    it 'goes straight to the address it checked, with a descriptive User-Agent, when a proxy is set' do
      saved = %w[http_proxy HTTP_PROXY https_proxy HTTPS_PROXY no_proxy NO_PROXY].to_h { |k| [k, ENV.fetch(k, nil)] }
      %w[http_proxy HTTP_PROXY https_proxy HTTPS_PROXY].each { |k| ENV[k] = 'http://127.0.0.1:9' }
      %w[no_proxy NO_PROXY].each { |k| ENV.delete(k) }
      received = []
      expect(fetch(serve('<p>ok</p>', received)).body).to eq('<p>ok</p>')
      expect(received.first).to start_with('GET /w/x HTTP/1.1')
      expect(received.first).to include("User-Agent: MonadicChat/#{Monadic::VERSION} (+https://github.com/yohasebe/monadic-chat)")
    ensure
      saved&.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
    end

    it 'keeps at most the bytes allowed of a body' do
      stub_const("#{described_class}::MAX_BYTES", 1000)
      result = fetch(serve('x' * 50_000, []))
      expect(result.body.bytesize).to eq(1000)
      expect(result.truncated).to be(true)
    end

    it 'gives up on a server that does not answer in time' do
      stub_const("#{described_class}::READ_TIMEOUT", 0.3)
      server = TCPServer.new('127.0.0.1', 0)
      silent = Thread.new { server.accept.tap { sleep 2 } rescue nil }
      started = described_class.now
      expect { fetch(server.addr[1]) }.to raise_error(Net::ReadTimeout)
      expect(described_class.now - started).to be < 2
    ensure
      silent&.kill
      server&.close
    end

    it 'connects only to a public address of the Wikipedia it asks' do
      allow(Monadic::Utils::PublicAddress).to receive(:check!).with('en.wikipedia.org')
                                                              .and_raise(Monadic::Utils::PublicAddress::Refused)
      expect(host.search_wikipedia(query: 'x')).to eq(error: 'Wikipedia could not be reached.')
    end
  end

  describe 'in a chat that hides words' do
    let(:words) { Monadic::Utils::Privacy::Words }
    let(:taint) { Monadic::Utils::Privacy::Taint }

    after do
      words::LOCK.synchronize { words::TABLES.clear }
      taint::LOCK.synchronize { taint::CHATS.clear }
    end

    it 'sends the placeholders the model wrote, never the hidden words' do
      session = { chat_id: Monadic::Workspace::Ids.generate(:chat), messages: [], parameters: { 'app_name' => 'WikiSpec' } }
      table = words.start!(session)
      table.confirm!('Ada Lovelace', 'PERSON')
      app = Object.new.extend(described_class::Tools)
      app.define_singleton_method(:settings) { {} }
      stub_const('APPS', { 'WikiSpec' => app })
      helper = Class.new do
        include BaseVendorHelper
        include InteractionUtils
        include FunctionCallErrorHandler
      end.new
      tools = %w[search_wikipedia read_wikipedia_article].map { |n| { 'type' => 'function', 'function' => { 'name' => n } } }
      Monadic::Utils::ToolDispatchGuard.record!(session, 'WikiSpec', tools)
      answering(answer(200, search_body), answer(200, '<p>Text</p>'))

      words.request do
        words.sent_with(table.snapshot)
        expect(words.tool_arguments('library_search', { query: '<<PERSON_1>>' })).to eq(query: 'Ada Lovelace')
        helper.run_tool_call('WikiSpec', session, 'search_wikipedia', { query: '<<PERSON_1>> notes' },
                             call_id: 'c1', error_text: ->(e) { e.message })
        helper.run_tool_call('WikiSpec', session, 'read_wikipedia_article', { title: '<<PERSON_1>>' },
                             call_id: 'c2', error_text: ->(e) { e.message })
      end

      expect(sent.size).to eq(2)
      expect(URI.decode_www_form(sent[0].query).to_h['q']).to eq('<<PERSON_1>> notes')
      expect(sent[1].path).to eq('/w/rest.php/v1/page/%3C%3CPERSON_1%3E%3E/html')
      sent.each { |uri| expect(URI.decode_www_form_component(uri.to_s)).not_to include('Ada', 'Lovelace') }
      expect(words::RESTORED_ARGUMENTS.keys).not_to include('search_wikipedia', 'read_wikipedia_article')
    end
  end
end
