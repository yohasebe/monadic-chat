# frozen_string_literal: true

require 'json'
require_relative 'area'
require_relative 'board'
require_relative 'channel'
require_relative 'desk'
require_relative 'draw_tool'
require_relative 'look'

module Monadic
  module Workbench
    # The tab of the work screen the AI's work brings forward: a tool that
    # worked on the files, the whiteboard or the browser brings that tab
    # before the user who asked (Board#focus!), once, when it succeeded.
    # A refusal, an error or a result that says nothing was done brings
    # nothing forward, nor does a job that finished after its reply.
    module Focus
      # The tools and the tab their work is on. show_on_workbench and
      # look_at_workbench name an item: its tab (see area_for).
      AREAS = {
        DrawTool::NAME => Area::WHITEBOARD,
        'put_on_workbench' => Area::FILES,
        'write_section' => Area::FILES,
        'point_at_workbench' => Area::FILES,
        'start_browser' => Area::BROWSER,
        'browser_navigate' => Area::BROWSER,
        'browser_click' => Area::BROWSER,
        'browser_type' => Area::BROWSER,
        'browser_scroll' => Area::BROWSER,
        'browser_press_key' => Area::BROWSER,
        'browser_select' => Area::BROWSER,
        'browser_back' => Area::BROWSER,
        'browser_forward' => Area::BROWSER,
        'annotate_elements' => Area::BROWSER,
        'open_in_browser' => Area::BROWSER,
        'press_in_browser' => Area::BROWSER,
        'scroll_browser' => Area::BROWSER,
        'browser_history' => Area::BROWSER
      }.freeze
      # The tools whose tab is that of the item they name.
      BY_ITEM = %w[show_on_workbench look_at_workbench].freeze
      # What a result that did nothing on the work screen says.
      NOT_DONE = %w[written_not_shown press_offered].freeze

      module_function

      # After the tool name ran for caller (a Caller, or nil) with args
      # (by Symbol or String) and gave value: its tab is brought forward for
      # the caller's connection when it succeeded. Never raises.
      def after_tool(caller, name, args, value)
        return false unless caller && succeeded?(value)

        board = Board.existing(caller.chat_id) or return false
        area = area_for(board, name.to_s, args) or return false
        return false unless Desk.area_allowed?(Desk.for_session(caller.session), area)
        return false unless board.focus!(tab: caller.tab, generation: caller.generation, area: area,
                                         request_id: caller.request_id, voice: caller.voice == true,
                                         since: caller.voice ? caller.attention : nil)

        Channel.changed(caller.chat_id)
        true
      rescue StandardError => e
        Monadic::Utils::ExtraLogger.log { "[Workbench] No tab brought forward: #{e.class}" } if defined?(Monadic::Utils::ExtraLogger)
        false
      end

      # The tab the tool's work is on, or nil: a file shown by its path is
      # the files'; a look at what the user has in front brings nothing.
      def area_for(board, name, args)
        return AREAS[name] unless BY_ITEM.include?(name)

        named = (args || {}).then { |given| given[:item] || given['item'] }.to_s
        return name == 'show_on_workbench' ? Area::FILES : nil if named.empty?
        return named if Area::NAMES.include?(named)

        found = board.item(named)
        found && Area.of(found)
      end

      # Whether value is the result of work done: not a refusal or an
      # error ("❌ …"), nor a Hash or JSON that says it failed or did nothing.
      def succeeded?(value)
        return true if value.is_a?(Look::Result)
        return false if value.nil?
        return hash_succeeded?(value) if value.is_a?(Hash)

        text = value.to_s.strip
        return false if text.empty? || text.start_with?('❌')
        return true unless text.start_with?('{')

        hash_succeeded?(JSON.parse(text))
      rescue JSON::ParserError
        true
      end

      def hash_succeeded?(hash)
        get = ->(key) { hash[key] || hash[key.to_s] }
        return false if get.call(:success) == false || get.call(:error) || get.call(:error_code)

        !NOT_DONE.include?(get.call(:status).to_s)
      end
    end
  end
end
