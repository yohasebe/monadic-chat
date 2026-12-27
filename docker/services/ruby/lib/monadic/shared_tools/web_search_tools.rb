# frozen_string_literal: true

require 'net/http'
require 'uri'
require_relative '../utils/shared_path_guard'
require_relative '../workbench/chat_output'
require_relative '../utils/public_address'

# Unified Web Search Tools for Monadic Chat
# Consolidates web search and content fetching capabilities
#
# This module provides:
# - Provider-aware web search (native or Tavily)
# - URL content fetching with HTTP/HTTPS
# - Tavily API integration for providers without native search
#
# Usage in MDSL:
#   tools do
#     import_shared_tools :web_search_tools, visibility: "conditional"
#   end
#
# Available tools:
#   - search_web: Search the web using provider-native or Tavily API
#   - fetch_web_content: Fetch and save content from a URL
#   - tavily_search: Direct Tavily API search (conditional - requires API key)
#   - tavily_fetch: Fetch content via Tavily API (conditional - requires API key)

module MonadicSharedTools
  module WebSearchTools
    include MonadicHelper

    # Check if web search tools are available
    # Returns true if either:
    # 1. Provider has native web search (OpenAI, Claude, Gemini, Grok)
    # 2. Tavily API key is configured
    def self.available?
      # Check for Tavily API key
      has_tavily = CONFIG && !CONFIG["TAVILY_API_KEY"].to_s.strip.empty?

      # Native search providers are always available (provider-side check)
      # This check is primarily for Tavily availability
      has_tavily
    end

    # Search the web using provider-appropriate search method
    #
    # Automatically routes to the best search backend based on AI provider:
    # - OpenAI: Native web search
    # - Claude: Native web search
    # - Gemini: URL Context feature
    # - Grok: Grok Live Search
    # - DeepSeek: DeepSeek's Search API
    # - Mistral: Mistral's web search
    # - Cohere: Tavily API (requires TAVILY_API_KEY)
    #
    # @param query [String] The search query
    # @param max_results [Integer] Maximum number of results to return (default: 5)
    # @return [String, Hash] Search results or status message
    #
    # @example Search for Python documentation
    #   search_web(query: "Python asyncio tutorial", max_results: 5)
    #
    # @example Search recent news
    #   search_web(query: "AI breakthroughs 2025")
    def search_web(query:, max_results: 5, **_)
      # Validate input
      unless query
        return {
          success: false,
          error: "Query parameter is required"
        }
      end

      if query.to_s.strip.empty?
        return {
          success: false,
          error: "Query cannot be empty"
        }
      end

      # A DeepSeek app searches through DeepSeek's own API, never Tavily.
      return deepseek_search(query: query, count: max_results) if respond_to?(:deepseek_search)
      # A Mistral app searches through Mistral's own web search, never Tavily.
      return mistral_web_search(query: query) if respond_to?(:mistral_web_search)

      # Prefer a real search backend whenever Tavily is configured.
      #
      # Provider-native web search runs automatically on the provider side and
      # does NOT route through this function tool. So when `search_web` is
      # actually invoked as a function, the model wants concrete results — for
      # every provider, route to Tavily if a key is present. Returning a
      # native-search placeholder here (the old behavior) was a dead end for
      # apps without native search enabled: the model got no results and
      # retried in a loop.
      if CONFIG["TAVILY_API_KEY"] && respond_to?(:tavily_search)
        return tavily_search(query: query, n: max_results)
      end

      # No Tavily key. If the provider has native web search, it will handle
      # the query directly (this call is a no-op nudge). Otherwise report that
      # search is unavailable. Use a provider-agnostic message: the previous
      # code hardcoded "Claude's native ..." for every non-OpenAI provider,
      # which mislabeled Grok/Gemini/etc. in agent-host contexts where
      # `self.class.name` does not carry the provider name.
      provider = self.class.name.to_s.downcase
      has_native = %w[openai claude gemini grok meta].any? { |p| provider.include?(p) }
      if has_native
        return "Web search is handled by the AI model's native search. " \
               "Please continue your response based on the search query: #{query}"
      end

      { success: false, error: "Web search is not available. Please ensure TAVILY_API_KEY is configured." }
    end

    # Fetch web content from a URL and save to shared folder
    #
    # Downloads content from the specified URL using HTTP/HTTPS and saves it
    # to a timestamped file in the shared folder for later access.
    #
    # Features:
    # - HTTP/HTTPS support with SSL, from public addresses only (PublicAddress,
    #   redirects included; the connection goes to the address checked)
    # - Custom User-Agent header
    # - Automatic file naming with timestamp
    # - Error handling for network issues
    # - Timeout protection (5s open, 10s read)
    #
    # @param url [String] The URL to fetch content from
    # @param timeout [Integer] Request timeout in seconds (default: 10)
    # @return [Hash] Success status, filepath, and metadata
    #
    # @example Fetch Wikipedia article
    #   fetch_web_content(url: "https://en.wikipedia.org/wiki/Ruby_(programming_language)")
    #   # => {success: true, filepath: "web_content_20250129_143025.txt", ...}
    #
    # @example Fetch with custom timeout
    #   fetch_web_content(url: "https://example.com/large-file", timeout: 30)
    # time_limit: seconds the caller gives the whole fetch (a live
    # conversation's, shorter than WEB_FETCH_DEADLINE), never more than that.
    def fetch_web_content(url:, timeout: 10, session: nil, workbench: nil, time_limit: WEB_FETCH_DEADLINE, **_)
      uri = web_fetch_uri(url) or return web_fetch_error(:invalid_url)
      limit = time_limit.to_i.clamp(1, WEB_FETCH_DEADLINE)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + limit
      response = nil
      (WEB_FETCH_REDIRECTS + 1).times do
        addresses = Monadic::Utils::PublicAddress.check!(uri.hostname)
        response = web_fetch_from(addresses, uri, timeout.to_i.clamp(1, 120), deadline)
        location = response['Location'].to_s
        break unless response.code.to_s.match?(/\A30[12378]\z/) && !location.empty?

        uri = web_fetch_uri(URI.join(uri, location).to_s) or return web_fetch_error(:invalid_url)
        response = nil
      end
      return web_fetch_error(:too_many_redirects) unless response
      return web_fetch_error(:http_status).merge(status_code: response.code.to_s) unless response.code.to_s == '200'

      # Interpret the raw body as UTF-8 and scrub invalid bytes rather than
      # transcoding (the response is ASCII-8BIT and `encoding: 'UTF-8'` raises
      # on non-ASCII bytes, e.g. a Cyrillic page).
      body = response.body.to_s.dup.force_encoding('UTF-8').scrub
      filename, filepath = keep_web_content(body, session, workbench)

      result = {
        success: true,
        filepath: filename,
        full_path: filepath,
        size: response.body.to_s.bytesize,
        url: url,
        status_code: response.code,
        content_type: response['Content-Type'],
        message: "Content successfully fetched from #{url} and saved to #{filename}"
      }
      result[:truncated] = true if response.respond_to?(:truncated) && response.truncated
      result
    rescue Monadic::Utils::PublicAddress::Refused
      web_fetch_error(:blocked_address)
    rescue NoChatFolder => e
      { success: false, error: e.message }
    rescue Net::OpenTimeout, Net::ReadTimeout
      web_fetch_error(:timeout)
    rescue URI::Error
      web_fetch_error(:invalid_url)
    rescue StandardError
      web_fetch_error(:unreachable)
    end

    WEB_FETCH_REDIRECTS = 3
    # Bytes of a page kept at most (the rest is not read), and seconds the
    # whole fetch may take, redirects included.
    WEB_FETCH_MAX_BYTES = 5 * 1024 * 1024
    WEB_FETCH_DEADLINE = 120
    WEB_FETCH_ERRORS = {
      invalid_url: "Invalid URL format. Only HTTP and HTTPS URLs are supported.",
      blocked_address: "This address is on a local or private network, which is not fetched.",
      too_many_redirects: "The address redirected too many times.",
      http_status: "The address did not return the page.",
      timeout: "The address did not answer in time.",
      unreachable: "The address could not be reached."
    }.freeze

    def web_fetch_error(code)
      { success: false, error_code: code.to_s, error: WEB_FETCH_ERRORS.fetch(code) }
    end

    # An http(s) address with a host and no user information, or nil.
    def web_fetch_uri(url)
      uri = URI.parse(url.to_s)
      uri if %w[http https].include?(uri.scheme&.downcase) && uri.host && !uri.host.empty? && uri.userinfo.nil?
    rescue URI::Error
      nil
    end

    # The answer from the first of the checked public addresses that can be
    # reached: the connection goes to that address (the name is not looked
    # up again), and TLS still checks the host's name.
    def web_fetch_from(addresses, uri, timeout, deadline)
      addresses.each_with_index do |address, index|
        return web_fetch_request(uri, address, timeout, deadline)
      rescue Net::OpenTimeout, SystemCallError, SocketError
        raise if index == addresses.length - 1
      end
    end

    # The answer as it came (not decompressed), with at most
    # WEB_FETCH_MAX_BYTES of its body (truncated when there was more), read
    # before deadline (monotonic seconds; Net::ReadTimeout past it).
    WebFetchAnswer = Struct.new(:code, :headers, :body, :truncated) do
      def [](name)
        headers[name.to_s.downcase]
      end
    end

    class WebFetchFull < StandardError; end

    def web_fetch_request(uri, address, timeout, deadline)
      http = Net::HTTP.new(uri.hostname, uri.port, nil)
      http.ipaddr = address
      http.use_ssl = uri.scheme == 'https'
      http.open_timeout = [5, web_fetch_left(deadline)].min
      http.read_timeout = [timeout, web_fetch_left(deadline)].min
      http.start do |connection|
        request = Net::HTTP::Get.new(uri)
        request['User-Agent'] = 'Monadic Chat Web Tools'
        # Asked for as it is, so the bytes read are the bytes kept.
        request['Accept-Encoding'] = 'identity'
        answer = nil
        begin
          connection.request(request) do |response|
            headers = response.to_hash.transform_values { |values| values.join(', ') }
            answer = WebFetchAnswer.new(response.code, headers, +''.b, false)
            response.read_body do |chunk|
              raise Net::ReadTimeout if web_fetch_left(deadline) <= 0

              room = WEB_FETCH_MAX_BYTES - answer.body.bytesize
              answer.body << chunk.b.byteslice(0, room)
              next if chunk.bytesize <= room

              answer.truncated = true
              raise WebFetchFull
            end
          end
        rescue WebFetchFull
          nil
        end
        answer
      end
    end

    def web_fetch_left(deadline)
      deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
    private :web_fetch_error, :web_fetch_uri, :web_fetch_from, :web_fetch_request, :web_fetch_left

    # Keeps a fetched page as a text file in a run folder of the reply's
    # chat (so it goes with the turn that fetched it). Returns [path in the
    # shared folder, full path]; raises NoChatFolder without a chat folder.
    def keep_web_content(body, session, workbench)
      name = "web_content_#{Time.now.strftime('%Y%m%d_%H%M%S')}.txt"
      app_name = session.respond_to?(:[]) ? session.dig(:parameters, 'app_name') : nil
      job = Monadic::Workbench::ChatOutput.run_folder(session: session, workbench: workbench, app_name: app_name || self.class.name)
      raise NoChatFolder, "There is no chat folder to keep the page in." unless job

      path = Monadic::Workbench::ChatOutput.keep(job, name, body)
      [path, File.join(Monadic::Utils::Environment.shared_volume, path)]
    end

    class NoChatFolder < StandardError; end

    # Search the web using Tavily API
    #
    # Performs a web search using the Tavily API, which provides search results
    # optimized for AI applications. Requires TAVILY_API_KEY to be configured.
    #
    # Note: This method delegates to TavilyHelper.tavily_search if available.
    # It is exposed as a tool for providers without native search capabilities.
    #
    # @param query [String] The search query
    # @param n [Integer] Number of results to return (default: 3, max: 10)
    # @return [Hash] Search results with URLs, titles, and content snippets
    #
    # @example Basic search
    #   tavily_search(query: "latest AI news", n: 5)
    #
    # @example Research query
    #   tavily_search(query: "quantum computing breakthroughs 2025", n: 10)
    def tavily_search(query:, n: 3, **_)
      # Validate query
      if query.to_s.strip.empty?
        return { error: "Query cannot be empty" }
      end

      # Delegate to TavilyHelper if available
      if respond_to?(:super_method_missing, true) || defined?(TavilyHelper)
        begin
          # Call the TavilyHelper implementation via super or direct call
          super(query: query, n: n)
        rescue NoMethodError
          { error: "Tavily search is not available. Please include TavilyHelper in your app." }
        end
      else
        { error: "Tavily search is not available. Please include TavilyHelper in your app." }
      end
    end

    # Fetch content from a URL using Tavily API
    #
    # Extracts and returns the full content of a webpage using Tavily's extract API.
    # Useful for getting detailed content from URLs found in search results.
    #
    # Note: This method delegates to the tavily_fetch implementation in
    # interaction_utils.rb if available.
    #
    # @param url [String] The URL to fetch content from
    # @return [Hash, String] Extracted content or error message
    #
    # @example Fetch article content
    #   tavily_fetch(url: "https://example.com/article")
    def tavily_fetch(url:, **_)
      # Validate URL
      if url.to_s.strip.empty?
        return { error: "URL cannot be empty" }
      end

      # Delegate to the real implementation (InteractionUtils#tavily_fetch) via
      # super if it is in the ancestor chain; otherwise report it's unavailable.
      # (The previous `method_defined?` guard called a Module method on an
      # instance and raised NoMethodError.)
      begin
        super(url: url)
      rescue NoMethodError
        { error: "Tavily fetch is not available. Please include TavilyHelper in your app." }
      end
    end
  end
end
