# frozen_string_literal: true

require 'erb'
require 'json'
require 'net/http'
require 'nokogiri'
require 'uri'
require_relative '../version'
require_relative '../utils/public_address'

# Wikipedia for the AI, in every app whose desk allows it (`wikipedia`,
# Workbench::Desk) while the setting allows it (WikipediaSetting):
# search_wikipedia and read_wikipedia_article.
#
# Requests go only to https://<language>.wikipedia.org, the host made from
# a checked language code, straight to a public address of that host (no
# proxy), with the query or title encoded. A redirect is followed only on
# the same host. The body read and the time taken are bounded. An error
# says the status only.
#
# The arguments are sent as the model wrote them: in a chat that hides
# words they keep their placeholders (Privacy::Words puts back the words
# only for the tools that read on this machine).
module MonadicSharedTools
  module Wikipedia
    module_function

    LANGUAGE = /\A[a-z]{2,3}(-[a-z]+){0,2}\z/
    LANGUAGE_MAX = 16
    SEARCH_RESULTS = 5
    ARTICLE_CHARS = 12_000
    MAX_BYTES = 5 * 1024 * 1024
    OPEN_TIMEOUT = 5
    READ_TIMEOUT = 10
    DEADLINE = 30
    REDIRECTS = 3
    # Seconds a 429's Retry-After is waited for, once; longer is not waited.
    RETRY_WAIT_MAX = 5
    USER_AGENT = "MonadicChat/#{Monadic::VERSION} (+https://github.com/yohasebe/monadic-chat)".freeze
    # Parts of an article's page that are not its text.
    NOT_TEXT = 'script, style, link, meta, sup.reference, .mw-ref, .reference, .references, .reflist, ' \
               '.mw-references-wrap, .navbox, .metadata, .mw-editsection, .noprint, .hatnote, figure, table.infobox'
    BLOCKS = 'p, li, dt, dd, tr, blockquote, figcaption, h1, h2, h3, h4, h5, h6, section, div, br'

    class Failed < StandardError
      attr_reader :status

      def initialize(message, status = nil)
        super(message)
        @status = status
      end
    end

    Answer = Struct.new(:code, :headers, :body, :truncated)

    # The language code, lower case, or nil when it is not one.
    def language_of(language)
      code = language.to_s.strip.downcase
      code = 'en' if code.empty?
      code if code.length <= LANGUAGE_MAX && code.match?(LANGUAGE)
    end

    def host_for(language)
      "#{language}.wikipedia.org"
    end

    # The title as a part of a path: spaces as underscores, every other
    # character but letters, digits and -._~ encoded (a slash too).
    def title_segment(title)
      ERB::Util.url_encode(title.to_s.strip.tr(' ', '_'))
    end

    def article_url(language, title)
      "https://#{host_for(language)}/wiki/#{title_segment(title)}"
    end

    def search_uri(language, query)
      URI::HTTPS.build(host: host_for(language), path: '/w/rest.php/v1/search/page',
                       query: URI.encode_www_form(q: query, limit: SEARCH_RESULTS))
    end

    def article_uri(language, title)
      URI::HTTPS.build(host: host_for(language), path: "/w/rest.php/v1/page/#{title_segment(title)}/html")
    end

    # Text of a piece of HTML, without its tags.
    def plain(html)
      Nokogiri::HTML.fragment(html.to_s).text.gsub(/\s+/, ' ').strip
    end

    # The text of an article's HTML, one block a line, headings marked.
    def article_text(html)
      doc = Nokogiri::HTML(html.to_s)
      doc.css(NOT_TEXT).each(&:remove)
      doc.css('h2, h3, h4, h5, h6').each { |heading| heading.add_previous_sibling(Nokogiri::XML::Text.new("\n## ", doc)) }
      doc.css(BLOCKS).each { |block| block.add_next_sibling(Nokogiri::XML::Text.new("\n", doc)) }
      body = doc.at('body') || doc
      body.text.gsub(/[ \t ]+/, ' ').gsub(/ *\n */, "\n").gsub(/\n{3,}/, "\n\n").strip
    end

    # The answer of a GET of uri (https, on the host of language), following
    # redirects on that host only, waiting once for a short Retry-After.
    def get(uri, language)
      host = host_for(language)
      deadline = now + DEADLINE
      waited = false
      redirects = 0
      loop do
        raise Failed, 'Wikipedia was asked for an address that is not its own.' unless own?(uri, host)

        answer = request(uri, deadline)
        code = answer.code.to_i
        if code == 429 && !waited
          wait = retry_after(answer)
          raise Failed.new('Wikipedia limits requests now; try again later.', 429) unless wait && wait <= [RETRY_WAIT_MAX, deadline - now].min

          waited = true
          pause(wait)
          next
        end
        if [301, 302, 303, 307, 308].include?(code)
          redirects += 1
          raise Failed, 'Wikipedia redirected too many times.' if redirects > REDIRECTS

          location = answer.headers['location'].to_s
          raise Failed.new('Wikipedia answered with a redirect elsewhere.', code) if location.empty?

          uri = URI.join(uri, location)
          next
        end
        raise Failed.new('Wikipedia limits requests now; try again later.', 429) if code == 429
        raise Failed.new("Wikipedia answered with status #{code}.", code) unless code == 200

        return answer
      end
    rescue URI::Error
      raise Failed, 'Wikipedia answered with a redirect elsewhere.'
    end

    def own?(uri, host)
      uri.is_a?(URI::HTTPS) && uri.host.to_s.downcase == host && uri.port == 443 && uri.userinfo.nil?
    end

    def retry_after(answer)
      value = answer.headers['retry-after'].to_s.strip
      value.match?(/\A\d{1,4}\z/) ? value.to_i : nil
    end

    def pause(seconds)
      sleep(seconds)
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    # One GET of uri, straight to a public address of its host.
    def request(uri, deadline)
      addresses = Monadic::Utils::PublicAddress.check!(uri.hostname)
      addresses.each_with_index do |address, index|
        return http_get(uri, deadline, address)
      rescue Net::OpenTimeout, SystemCallError, SocketError
        raise if index == addresses.length - 1
      end
    end

    # The answer of one GET of uri from address, read before deadline, with
    # at most MAX_BYTES of its body. No proxy is used.
    def http_get(uri, deadline, address)
      http = Net::HTTP.new(uri.hostname, uri.port, nil)
      http.ipaddr = address
      http.use_ssl = uri.scheme == 'https'
      http.open_timeout = [OPEN_TIMEOUT, deadline - now].min
      http.read_timeout = [READ_TIMEOUT, deadline - now].min
      http.start do |connection|
        request = Net::HTTP::Get.new(uri)
        request['User-Agent'] = USER_AGENT
        request['Accept-Encoding'] = 'identity'
        answer = nil
        catch(:full) do
          connection.request(request) do |response|
            headers = response.to_hash.transform_values { |values| values.join(', ') }
            answer = Answer.new(response.code, headers, +''.b, false)
            response.read_body do |chunk|
              raise Net::ReadTimeout if deadline - now <= 0

              room = MAX_BYTES - answer.body.bytesize
              answer.body << chunk.b.byteslice(0, room)
              next if chunk.bytesize <= room

              answer.truncated = true
              throw :full
            end
          end
        end
        answer
      end
    end

    # What an error of a request becomes: its status at most.
    def failure(error)
      case error
      when Failed
        { error: error.message, status: error.status }.compact
      when Monadic::Utils::PublicAddress::Refused
        { error: 'Wikipedia could not be reached.' }
      when Net::OpenTimeout, Net::ReadTimeout
        { error: 'Wikipedia did not answer in time.' }
      else
        { error: 'Wikipedia could not be reached.' }
      end
    end

    BAD_LANGUAGE = { error: "Give the language as a Wikipedia language code such as 'en', 'ja' or 'de'." }.freeze

    module Tools
      # Articles about query: title, description, excerpt and link of each.
      def search_wikipedia(query:, language: 'en')
        query = query.to_s.strip
        return { error: 'Give words to search Wikipedia for.' } if query.empty?

        code = Wikipedia.language_of(language) or return Wikipedia::BAD_LANGUAGE
        answer = Wikipedia.get(Wikipedia.search_uri(code, query), code)
        pages = JSON.parse(answer.body.to_s.dup.force_encoding('UTF-8').scrub)['pages']
        results = Array(pages).first(Wikipedia::SEARCH_RESULTS).filter_map do |page|
          next unless page.is_a?(Hash) && !page['title'].to_s.empty?

          { title: page['title'].to_s, description: page['description'].to_s,
            excerpt: Wikipedia.plain(page['excerpt']), url: Wikipedia.article_url(code, page['key'] || page['title']) }
        end
        { results: results, language: code }
      rescue JSON::ParserError
        { error: 'Wikipedia answered in a form that could not be read.' }
      rescue StandardError => e
        Wikipedia.failure(e)
      end

      # An article as plain text, ARTICLE_CHARS characters from offset.
      def read_wikipedia_article(title:, language: 'en', offset: 0)
        title = title.to_s.strip
        return { error: 'Give the title of the article to read.' } if title.empty?

        code = Wikipedia.language_of(language) or return Wikipedia::BAD_LANGUAGE
        answer = Wikipedia.get(Wikipedia.article_uri(code, title), code)
        text = Wikipedia.article_text(answer.body.to_s.dup.force_encoding('UTF-8').scrub)
        offset = [offset.to_i, 0].max
        part = text[offset, Wikipedia::ARTICLE_CHARS].to_s
        next_offset = offset + part.length
        { title: title, url: Wikipedia.article_url(code, title), language: code, text: part,
          next_offset: next_offset < text.length ? next_offset : nil }
      rescue StandardError => e
        Wikipedia.failure(e)
      end
    end
  end
end
