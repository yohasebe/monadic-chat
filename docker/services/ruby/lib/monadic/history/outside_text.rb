# frozen_string_literal: true

require 'set'
require_relative '../code_run_consent'
require_relative '../shared_tools/registry'
require_relative '../shared_tools/tavily_definitions'

module Monadic
  module History
    # Whether the reply being written has read text from outside (a web
    # page, the browser, search results, what code printed). The user's
    # past chats are not searched or read in it after that: such a text
    # could tell the AI to look for something in them. The user's next
    # message starts a reply that has read nothing yet.
    module OutsideText
      # The tools whose results hold such text (ToolRun), by name, besides
      # those of the web search (TavilyDefinitions.web_search_tool?) and
      # those that run code once the user allowed it (code_tools).
      TOOLS = %w[
        gemini_web_search search_wikipedia read_wikipedia_article
        open_in_browser press_in_browser scroll_browser browser_history
        debug_application dispatch_parallel_tasks ask_second_opinion
      ].to_set.freeze
      LIMIT = 1000

      @read = {}
      @lock = Mutex.new

      module_function

      # The reply running here ran the tool name.
      def after_tool(name)
        Monadic::CommonGround::Reply.after_tool(name, current) if defined?(Monadic::CommonGround::Reply)
        note if TOOLS.include?(name.to_s) || code_tools.include?(name.to_s) || Monadic::SharedTools::TavilyDefinitions.web_search_tool?(name)
      end

      # What code prints may be a page it fetched: every tool of the groups
      # that ask before running code (CodeRunConsent).
      def code_tools
        @code_tools ||= CodeRunConsent::GROUPS.flat_map { |group| MonadicSharedTools::Registry.tools_for(group.to_sym).map { |tool| tool.name.to_s } }.to_set
      end

      # What a reply of a Responses API holds besides a provider's own tools.
      OWN_ITEMS = %w[message reasoning function_call].freeze

      # An item of the reply began (its type): any other is a tool the
      # provider runs itself (a search of the web or of posts, code).
      def after_item(type)
        note unless type.nil? || OWN_ITEMS.include?(type.to_s)
      end

      # The reply request_id read such a text: also a provider's own search,
      # and a look at the browser (Workbench::Look::Browser).
      def note(request_id = current)
        return unless request_id

        Monadic::CommonGround::Reply.outside!(request_id) if defined?(Monadic::CommonGround::Reply)
        @lock.synchronize do
          @read[request_id] = true
          @read.shift while @read.size > LIMIT
        end
      end

      def read?(request_id)
        @lock.synchronize { @read.key?(request_id) }
      end

      def current
        defined?(Monadic::Workspace::RequestContext) ? Monadic::Workspace::RequestContext.current&.request_id : nil
      end

      def clear!
        @lock.synchronize { @read.clear }
      end
    end
  end
end
