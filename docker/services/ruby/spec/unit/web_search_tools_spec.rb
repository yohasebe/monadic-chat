require 'spec_helper'
require 'tmpdir'
require 'fileutils'
require_relative '../../lib/monadic/shared_tools/web_search_tools'

RSpec.describe MonadicSharedTools::WebSearchTools do
  # Create a test class that includes the module
  let(:test_class) do
    Class.new do
      include MonadicSharedTools::WebSearchTools

      # Mock respond_to? to simulate TavilyHelper presence
      def respond_to?(method_name, include_private = false)
        method_name == :tavily_search || super
      end

      # Mock tavily_search to prevent actual API calls
      def tavily_search(query:, n: 3)
        { success: true, query: query, results_count: n }
      end
    end
  end

  describe '.available?' do
    it 'returns true when a Tavily key is configured' do
      original = CONFIG["TAVILY_API_KEY"]
      CONFIG["TAVILY_API_KEY"] ||= "test-key"
      expect(described_class.available?).to be true
    ensure
      original.nil? ? CONFIG.delete("TAVILY_API_KEY") : CONFIG["TAVILY_API_KEY"] = original
    end
  end

  describe 'Provider detection and routing' do
    context 'when TAVILY_API_KEY is configured' do
      before do
        allow(CONFIG).to receive(:[]).with('TAVILY_API_KEY').and_return('test-key')
      end

      # A real search backend is preferred for every provider. Native search
      # runs on the provider side and does not route through this function, so
      # an actual search_web call always wants concrete results.
      %w[openai claude gemini grok].each do |provider|
        it "routes #{provider} to Tavily instead of a native placeholder" do
          instance = test_class.new
          allow(instance.class).to receive(:name).and_return("Chat#{provider.capitalize}")
          result = instance.search_web(query: 'test query', max_results: 5)
          expect(result).to be_a(Hash)
          expect(result[:success]).to be true
          expect(result[:results_count]).to eq(5)
        end
      end
    end

    context 'when TAVILY_API_KEY is NOT configured' do
      before do
        allow(CONFIG).to receive(:[]).with('TAVILY_API_KEY').and_return(nil)
      end

      it 'returns a provider-agnostic native-search notice for native providers' do
        instance = test_class.new
        allow(instance.class).to receive(:name).and_return('ChatGrok')
        result = instance.search_web(query: 'test query')
        expect(result).to be_a(String)
        expect(result).to include("native search")
        # Regression: the old code hardcoded "Claude" for every non-OpenAI
        # provider, mislabeling Grok/Gemini. The message must not name a
        # specific provider it cannot verify.
        expect(result).not_to include('Claude')
      end
    end

    context 'with a DeepSeek app' do
      let(:instance) do
        Class.new do
          include MonadicSharedTools::WebSearchTools

          def deepseek_search(query:, count: 5)
            { "query" => query, "count" => count, "websearch_agent" => "deepseek" }
          end
        end.new
      end

      it "routes to DeepSeek's search and never to Tavily, with or without a Tavily key" do
        expect(instance).not_to receive(:tavily_search)
        [nil, 'test-key'].each do |key|
          allow(CONFIG).to receive(:[]).with('TAVILY_API_KEY').and_return(key)
          result = instance.search_web(query: 'test query', max_results: 4)
          expect(result).to eq({ "query" => "test query", "count" => 4, "websearch_agent" => "deepseek" })
        end
      end
    end

    context 'with a Mistral app' do
      let(:instance) do
        Class.new do
          include MonadicSharedTools::WebSearchTools

          def mistral_web_search(query:)
            { "query" => query, "websearch_agent" => "mistral" }
          end
        end.new
      end

      it "routes to Mistral's web search and never to Tavily, with or without a Tavily key" do
        expect(instance).not_to receive(:tavily_search)
        [nil, 'test-key'].each do |key|
          allow(CONFIG).to receive(:[]).with('TAVILY_API_KEY').and_return(key)
          result = instance.search_web(query: 'test query', max_results: 4)
          expect(result).to eq({ "query" => "test query", "websearch_agent" => "mistral" })
        end
      end
    end

    context 'with Tavily-dependent provider (Cohere)' do
      let(:instance) do
        test_class.new.tap do |obj|
          allow(obj.class).to receive(:name).and_return('ChatCohere')
        end
      end

      context 'when TAVILY_API_KEY is configured' do
        before do
          allow(CONFIG).to receive(:[]).with('TAVILY_API_KEY').and_return('test-key')
        end

        it 'routes to Tavily search' do
          result = instance.search_web(query: 'test query', max_results: 5)
          expect(result).to be_a(Hash)
          expect(result[:success]).to be true
          expect(result[:results_count]).to eq(5)
        end
      end

      context 'when TAVILY_API_KEY is not configured' do
        before do
          allow(CONFIG).to receive(:[]).with('TAVILY_API_KEY').and_return(nil)
        end

        it 'returns error message' do
          result = instance.search_web(query: 'test query')
          expect(result).to be_a(Hash)
          expect(result[:success]).to be false
          expect(result[:error]).to include('not available')
        end
      end
    end
  end

  describe '#fetch_web_content' do
    let(:instance) { test_class.new }

    # An answer as Net::HTTP gives it.
    def page_response(code, body, type = 'text/html', location: nil)
      headers = { 'Content-Type' => type, 'Location' => location }
      double('HTTP response', code: code, body: body).tap do |response|
        allow(response).to receive(:[]) { |name| headers[name] }
      end
    end

    describe 'addresses' do
      let(:addresses) do
        { 'example.com' => ['93.184.216.34'], 'next.example' => ['93.184.216.35'], 'rebind.example' => ['192.168.1.5'] }
      end

      # The real check, with names resolved here (no network).
      before do
        original = Monadic::Utils::PublicAddress.method(:check!)
        allow(Monadic::Utils::PublicAddress).to receive(:check!) do |host|
          original.call(host, resolver: ->(name) { addresses.fetch(name, []) })
        end
      end

      it 'fetches nothing from a local or private address, written or resolved' do
        expect(instance).not_to receive(:web_fetch_request)
        %w[http://127.0.0.1/ http://localhost:8080/ http://192.168.1.1/ http://10.0.0.2/ http://169.254.169.254/latest
           http://[::1]/ http://host.docker.internal/ http://2130706433/ http://rebind.example/].each do |url|
          expect(instance.fetch_web_content(url: url)).to include(success: false, error_code: 'blocked_address'), url
        end
      end

      it 'connects to the address it checked, and checks each redirect again' do
        asked = []
        allow(instance).to receive(:web_fetch_request) do |uri, address, *|
          asked << [uri.to_s, address]
          case uri.host
          when 'example.com' then page_response('302', '', location: 'https://next.example/a')
          when 'next.example' then page_response('301', '', location: 'http://rebind.example/admin')
          end
        end
        result = instance.fetch_web_content(url: 'https://example.com/')
        expect(result).to include(success: false, error_code: 'blocked_address')
        expect(asked).to eq([['https://example.com/', '93.184.216.34'], ['https://next.example/a', '93.184.216.35']])
      end

      it 'gives the whole fetch its own limit when the caller names none, and otherwise the seconds the caller has' do
        deadlines = []
        allow(instance).to receive(:web_fetch_request) do |*, deadline|
          deadlines << deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          page_response('404', '')
        end
        instance.fetch_web_content(url: 'https://example.com/', time_limit: 25)
        instance.fetch_web_content(url: 'https://example.com/', time_limit: 10_000)
        instance.fetch_web_content(url: 'https://example.com/')
        expect(deadlines[0]).to be_between(20, 25)
        own = described_class::WEB_FETCH_DEADLINE
        expect(deadlines[1..]).to all(be_between(own - 5, own))
      end

      it 'refuses a redirect to a local address written in it' do
        allow(instance).to receive(:web_fetch_request).and_return(page_response('307', '', location: 'http://127.1:7900/'))
        expect(instance.fetch_web_content(url: 'https://example.com/')).to include(error_code: 'blocked_address')
        expect(instance).to have_received(:web_fetch_request).once
      end

      describe 'the body' do
        # A server on this machine that answers once with body.
        def serve(body, headers = {})
          server = TCPServer.new('127.0.0.1', 0)
          Thread.new do
            client = server.accept
            client.readpartial(4096)
            head = { 'Content-Type' => 'text/plain', 'Content-Length' => body.bytesize }.merge(headers)
            client.write("HTTP/1.1 200 OK\r\n#{head.map { |k, v| "#{k}: #{v}" }.join("\r\n")}\r\n\r\n")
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
          uri = URI("http://local.test:#{port}/")
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
          instance.send(:web_fetch_request, uri, '127.0.0.1', 5, deadline)
        end

        it 'keeps at most the bytes allowed and reads no further' do
          stub_const("#{described_class}::WEB_FETCH_MAX_BYTES", 1000)
          answer = fetch(serve('x' * 50_000))
          expect(answer.body.bytesize).to eq(1000)
          expect(answer.truncated).to be(true)
        end

        it 'keeps a body within the limit whole, as it came (not decompressed)' do
          require 'zlib'
          gzip = Zlib.gzip('y' * 10_000)
          answer = fetch(serve(gzip, 'Content-Encoding' => 'gzip'))
          expect(answer.body).to eq(gzip.b)
          expect(answer.truncated).to be(false)
        end

        it 'goes straight to the address it checked when a proxy is set' do
          proxy = TCPServer.new('127.0.0.1', 0)
          reached = false
          watcher = Thread.new do
            proxy.accept.close
            reached = true
          rescue IOError, SystemCallError
            nil
          end
          port = serve('direct')
          saved = %w[http_proxy HTTP_PROXY https_proxy HTTPS_PROXY no_proxy NO_PROXY].to_h { |k| [k, ENV[k]] }
          begin
            %w[http_proxy HTTP_PROXY https_proxy HTTPS_PROXY].each { |k| ENV[k] = "http://127.0.0.1:#{proxy.addr[1]}" }
            %w[no_proxy NO_PROXY].each { |k| ENV.delete(k) }
            expect(fetch(port).body).to eq('direct')
          ensure
            saved.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
            proxy.close
            watcher.join(1)
          end
          expect(reached).to be(false)
        end

        it 'says a fetch that was cut' do
          allow(instance).to receive(:web_fetch_request)
            .and_return(described_class::WebFetchAnswer.new('200', { 'content-type' => 'text/plain' }, 'cut', true))
          allow(instance).to receive(:keep_web_content).and_return(['f.txt', '/f.txt'])
          expect(instance.fetch_web_content(url: 'https://example.com/')).to include(success: true, truncated: true)
        end
      end

      it 'fetches nothing from an address that carries a user name or password' do
        expect(instance).not_to receive(:web_fetch_request)
        result = instance.fetch_web_content(url: 'https://user:pass@example.com/')
        expect(result).to include(success: false, error_code: 'invalid_url')
        expect(result[:error]).not_to include('user', 'pass')
      end

      it 'says why it failed in fixed words, without the address' do
        allow(instance).to receive(:web_fetch_request).and_raise(Errno::ECONNREFUSED)
        result = instance.fetch_web_content(url: 'https://example.com/secret-path')
        expect(result).to include(success: false, error_code: 'unreachable')
        expect(result[:error]).not_to include('example.com', 'secret-path')
        allow(instance).to receive(:web_fetch_request).and_return(page_response('404', 'missing'))
        expect(instance.fetch_web_content(url: 'https://example.com/x')[:error]).not_to include('example.com')
      end
    end

    it 'accepts URL and timeout parameters, and keeps nothing without a chat' do
      # A temporary shared folder, never the user's.
      shared = Dir.mktmpdir('web-content-')
      allow(Monadic::Utils::Environment).to receive(:shared_volume).and_return(shared)
      allow(Monadic::Utils::Environment).to receive(:data_path).and_return(shared)

      # Stub the current transport boundary, so this unit test never connects.
      allow(Monadic::Utils::PublicAddress).to receive(:check!).with('example.com').and_return(['93.184.216.34'])
      expect(instance).to receive(:web_fetch_request)
        .with(have_attributes(host: 'example.com', port: 443), '93.184.216.34', 10, kind_of(Float))
        .and_return(page_response('200', 'Mock webpage content', 'text/plain'))

      result = instance.fetch_web_content(url: 'https://example.com', timeout: 10)
      expect(result).to be_a(Hash)
      # No chat here: the page is not kept, and nothing lands at the top.
      expect(result[:success]).to be false
      expect(result[:error]).to include('no chat folder')
      expect(Dir.children(shared)).to be_empty
    ensure
      FileUtils.rm_rf(shared) if shared
    end

    it "keeps the page in a run folder of the reply's chat, so it goes with that turn" do
      shared = File.realpath(Dir.mktmpdir('web-content-'))
      allow(Monadic::Utils::Environment).to receive(:shared_volume).and_return(shared)
      allow(Monadic::Utils::Environment).to receive(:data_path).and_return(shared)
      allow(Monadic::Utils::Environment).to receive(:state_path).and_return(File.join(shared, '.state'))
      allow(Monadic::Utils::PublicAddress).to receive(:check!).and_return(['93.184.216.34'])
      allow(instance).to receive(:web_fetch_request).and_return(page_response('200', 'Page', 'text/html'))
      chat = Monadic::Workspace::Ids.generate(:chat)

      result = instance.fetch_web_content(url: 'https://example.com', workbench: Struct.new(:chat_id).new(chat))
      expect(result[:filepath]).to match(%r{\Aconversations/[^/]+/artifacts/j_[a-z0-9]+/web_content_\d{8}_\d{6}\.txt\z})
      expect(File.read(result[:full_path])).to eq('Page')
      expect(File.read(File.join(shared, result[:filepath]))).to eq('Page')
    ensure
      FileUtils.rm_rf(shared) if shared
    end
  end

  describe '#tavily_search' do
    let(:instance) { test_class.new }

    it 'delegates to TavilyHelper when available' do
      result = instance.tavily_search(query: 'test', n: 3)
      expect(result).to be_a(Hash)
      expect(result[:success]).to be true
    end
  end

  describe '#tavily_fetch' do
    let(:instance) { test_class.new }

    before do
      # Mock interaction_utils method
      allow(instance).to receive(:tavily_fetch).with(url: 'https://example.com')
        .and_return('Mock fetched content')
    end

    it 'fetches URL content via Tavily' do
      result = instance.tavily_fetch(url: 'https://example.com')
      expect(result).to eq('Mock fetched content')
    end
  end

  describe 'Registry integration' do
    it 'is registered in the tool registry' do
      expect(MonadicSharedTools::Registry.group_exists?(:web_search_tools)).to be true
      expect(MonadicSharedTools::Registry.module_name_for(:web_search_tools)).to eq('MonadicSharedTools::WebSearchTools')
    end

    it 'defines 4 tools' do
      tools = MonadicSharedTools::Registry.tools_for(:web_search_tools)
      expect(tools.size).to eq(4)
      tool_names = tools.map { |t| t[:name] }
      expect(tool_names).to include('search_web', 'fetch_web_content', 'tavily_search', 'tavily_fetch')
    end

    it 'has conditional visibility' do
      expect(MonadicSharedTools::Registry.visibility_for(:web_search_tools)).to eq('conditional')
    end

    it 'has availability check' do
      original = CONFIG["TAVILY_API_KEY"]
      CONFIG["TAVILY_API_KEY"] ||= "test-key"
      expect(MonadicSharedTools::Registry.available?(:web_search_tools)).to be true
    ensure
      original.nil? ? CONFIG.delete("TAVILY_API_KEY") : CONFIG["TAVILY_API_KEY"] = original
    end
  end

  describe 'Backward compatibility' do
    it 'provides all tools from previous web_tools module' do
      tools = MonadicSharedTools::Registry.tools_for(:web_search_tools)
      tool_names = tools.map { |t| t[:name] }

      # web_tools had: search_web, fetch_web_content
      expect(tool_names).to include('search_web', 'fetch_web_content')
    end

    it 'provides all tools from previous tavily_search_tools module' do
      tools = MonadicSharedTools::Registry.tools_for(:web_search_tools)
      tool_names = tools.map { |t| t[:name] }

      # tavily_search_tools had: tavily_search, tavily_fetch
      expect(tool_names).to include('tavily_search', 'tavily_fetch')
    end

    it 'maintains WebSearchAgent routing logic' do
      # Without a Tavily key, native providers fall back to the native-search
      # notice string (never an error), regardless of provider name.
      allow(CONFIG).to receive(:[]).with('TAVILY_API_KEY').and_return(nil)
      instance = test_class.new

      native_providers = ['openai', 'claude', 'gemini', 'grok']
      native_providers.each do |provider|
        allow(instance.class).to receive(:name).and_return("Chat#{provider.capitalize}")
        result = instance.search_web(query: 'test')
        expect(result).to be_a(String)
        expect(result).not_to include('error')
      end
    end
  end
end
