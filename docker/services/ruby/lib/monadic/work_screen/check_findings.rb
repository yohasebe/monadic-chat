# frozen_string_literal: true

require 'uri'

module Monadic
  module WorkScreen
    # What a page said while it was checked (AppCheck), taken from the
    # browser's events: its errors, its warnings and what it asked the
    # network for. The same thing said again is counted, not kept again.
    #
    # Where each is read, since the browser tells some things twice and some
    # in one place only:
    #
    # - an error of a script: Runtime.exceptionThrown; what the page writes
    #   to its console: Runtime.consoleAPICalled;
    # - a request the page's policy refused: Audits (it never becomes a
    #   request that is paused); one that was paused and refused (the page
    #   going elsewhere): refused;
    # - a worker's errors and requests: Log only. Of the rest of Log, only
    #   an error of the browser's own rules that is not of the policy.
    class CheckFindings
      # Entries of a kind, characters of an entry and of an address.
      LIMIT = 20
      TEXT_CHARS = 500
      ADDRESS_CHARS = 200
      POLICY_TEXT = /Content Security Policy/i
      NOT_LISTED = 'An error that is not listed any more'
      CONTROL = /[\p{Cc}\p{Cf}\u2028\u2029]+/

      Kind = Struct.new(:said, :more)

      # address: the page's own, told as "the page".
      def initialize(address)
        @address = address
        @kinds = Hash.new { |all, kind| all[kind] = Kind.new({}, 0) }
        @ended = false
      end

      # What comes after this is not the application's.
      def finish = @ended = true

      def errors = list(:errors)
      def requests = list(:requests)

      # How often each error was said until now, for errors_since.
      def tally = [@kinds[:errors].said.dup, @kinds[:errors].more]

      # What of the errors was said since tally, also when it was said before.
      def errors_since(tally)
        said, more = tally
        kind = @kinds[:errors]
        again = kind.said.filter_map { |message, times| message if times > said.fetch(message, 0) }
        kind.more > more ? again + [NOT_LISTED] : again
      end

      # The warnings, and that a list is not whole.
      def warnings
        list(:warnings) + @kinds.filter_map do |name, kind|
          { 'message' => "#{kind.more} more #{name} are not listed" } if kind.more.positive?
        end
      end

      def take(event)
        params = event['params']
        return unless params.is_a?(Hash)

        case event['method']
        when 'Runtime.exceptionThrown' then thrown(params['exceptionDetails'])
        when 'Runtime.consoleAPICalled' then written(params)
        when 'Log.entryAdded' then logged(params['entry'])
        when 'Audits.issueAdded' then issue(params['issue'])
        end
      end

      # A request that was paused and not answered.
      def refused(params)
        url = params.dig('request', 'url').to_s
        note(:requests, "#{params['resourceType'].to_s.downcase}: #{shown(url)}") unless url == @address
      end

      # The page asked for a file, which it does not get.
      def file_asked
        note(:warnings, 'The page asked for a file to be chosen, which was cancelled')
      end

      # A dialog the page opened, which was closed, or accepted for a step.
      def dialog(type, accepted: false)
        note(:warnings, "The page opened a dialog (#{type}), which was #{accepted ? 'accepted' : 'closed'}")
      end

      private

      def list(kind)
        @kinds[kind].said.map do |message, times|
          times > 1 ? { 'message' => message, 'times' => times } : { 'message' => message }
        end
      end

      def note(name, text)
        return if @ended

        text = clean(text, TEXT_CHARS)
        kind = @kinds[name]
        if kind.said.key?(text) then kind.said[text] += 1
        elsif kind.said.size < LIMIT then kind.said[text] = 1
        else kind.more += 1
        end
      end

      def thrown(details)
        return unless details.is_a?(Hash)

        said = details.dig('exception', 'description') || details.dig('exception', 'value') || details['text']
        note(:errors, "#{place(details['lineNumber'], details['columnNumber'])}#{said}")
      end

      def written(params)
        kind = { 'error' => :errors, 'assert' => :errors, 'warning' => :warnings }[params['type']] or return
        note(kind, Array(params['args']).first(LIMIT).map { |arg| value(arg) }.join(' '))
      end

      # A value written to the console, as the console shows it.
      def value(arg)
        said = arg.key?('value') ? arg['value'] : arg['description'] || arg['type']
        (said.nil? ? 'null' : said).to_s[0, TEXT_CHARS]
      end

      def logged(entry)
        return unless entry.is_a?(Hash)

        text = entry['text'].to_s
        case entry['source']
        when 'worker'
          if text.match?(POLICY_TEXT) then note(:requests, "worker: #{asked_for(text)}")
          elsif entry['level'] == 'error' then note(:errors, text)
          elsif entry['level'] == 'warning' then note(:warnings, text)
          end
        when 'security'
          note(:errors, text) if entry['level'] == 'error' && !text.match?(POLICY_TEXT)
        end
      end

      def issue(issue)
        return unless issue.is_a?(Hash) && issue['code'] == 'ContentSecurityPolicyIssue'

        details = issue.dig('details', 'contentSecurityPolicyIssueDetails')
        return if !details.is_a?(Hash) || details['isReportOnly']

        directive = details['violatedDirective']
        # Inline code or eval, which the policy given with the page lets run:
        # refused by one the page has itself.
        return note(:warnings, "The page's own policy refused a part of it (#{directive})") unless details['contentSecurityPolicyViolationType'] == 'kURLViolation'

        url = details['blockedURL'].to_s
        # The browser names no address that has no host (data:, blob:).
        return note(:requests, "#{directive}: #{shown(url)}") if url.include?('://')

        note(:warnings, "An address of this page's own is not allowed here (#{directive})")
      end

      # The address a refusal of the policy names in its text.
      def asked_for(text)
        address = text[%r{(?:https?|wss?|ftp|file)://[^\s'"]+}]
        address ? shown(address.sub(/[.,;]+\z/, '')) : 'an address outside'
      end

      # url without what may be in it of the user's: name, query, fragment.
      def shown(url)
        return "#{url[/\A\w+/]}:" if url.match?(/\A(?:data|blob):/)

        # One of the page's own is a file it takes to be beside it.
        clean(url.sub(@address, './').sub(/[?#].*\z/m, '').sub(%r{\A(\w+://)[^/@]*@}, '\1'), ADDRESS_CHARS)
      end

      def place(line, column)
        line ? "line #{line + 1}, column #{column.to_i + 1}: " : ''
      end

      def clean(text, limit)
        text.to_s[0, limit * 2].scrub.gsub(@address, 'the page').gsub(CONTROL, ' ').squeeze(' ').strip[0, limit]
      end
    end
  end
end
