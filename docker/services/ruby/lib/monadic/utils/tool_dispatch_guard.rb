# frozen_string_literal: true

require "set"

module Monadic
  module Utils
    # Limits tool calls to the tools offered to the model.
    #
    # Each provider helper records the tool names of the request it is about to
    # send (`record!`), and checks a returned call against them right before it
    # runs the tool (`refusal`). A name that was not offered in the latest
    # request for the app, including any name when nothing was recorded, is
    # refused and its method is not called.
    #
    # The record is kept for the code path that sent the request (fiber-local),
    # not in the session: a helper posts a request, reads its response and runs
    # its tools on one path, so a turn that overlaps it in the same session
    # (another thread) keeps a record of its own. A request sent from inside a
    # tool with a session of its own (the code agents) is recorded under that
    # session and leaves the outer record alone.
    module ToolDispatchGuard
      module_function

      STORE_KEY = :monadic_offered_tool_names
      # Records kept per code path; the oldest is dropped beyond this, and a
      # call checked against a dropped record is refused.
      MAX_RECORDS = 32

      # Tool names in a request's tools, for every provider's shape:
      # {name:}, {function: {name:}}, {type: "function", name:} and Gemini's
      # {function_declarations: [{name:}]}. Entries without a name (native or
      # server tools) are skipped.
      def offered_names(tools)
        list = tools.is_a?(Hash) ? [tools] : Array(tools)
        list.each_with_object(Set.new) do |entry, names|
          next unless entry.is_a?(Hash)

          decls = entry["function_declarations"] || entry[:function_declarations] ||
                  entry["functionDeclarations"] || entry[:functionDeclarations]
          if decls
            Array(decls).each { |d| add_name(names, d) }
          else
            add_name(names, entry)
          end
        end
      end

      # The tools without those named in names, in every provider's shape
      # (a Gemini declarations entry keeps the others, and goes when none is
      # left). Entries without a name (native or server tools) stay.
      def without(tools, names)
        names = Set.new(Array(names).map { |name| normalize(name) })
        return tools if names.empty?
        return without([tools], names).first if tools.is_a?(Hash)
        return tools unless tools.is_a?(Array)

        tools.filter_map do |entry|
          next entry unless entry.is_a?(Hash)

          decls_key = %w[function_declarations functionDeclarations].find { |k| entry.key?(k) } ||
                      %i[function_declarations functionDeclarations].find { |k| entry.key?(k) }
          if decls_key
            kept = Array(entry[decls_key]).reject { |d| names.include?(name_of(d)) }
            kept.empty? ? nil : entry.merge(decls_key => kept)
          else
            names.include?(name_of(entry)) ? nil : entry
          end
        end
      end

      # Of tools, those named in names and no other, in every provider's
      # shape: an entry without a name (a native or server tool) goes too,
      # and a Gemini declarations entry goes when none of its own is left.
      def only(tools, names)
        names = Set.new(Array(names).map { |name| normalize(name) })
        return only([tools], names).first if tools.is_a?(Hash)
        return tools unless tools.is_a?(Array)

        tools.filter_map do |entry|
          next nil unless entry.is_a?(Hash)

          decls_key = %w[function_declarations functionDeclarations].find { |k| entry.key?(k) } ||
                      %i[function_declarations functionDeclarations].find { |k| entry.key?(k) }
          if decls_key
            kept = Array(entry[decls_key]).select { |d| names.include?(name_of(d)) }
            kept.empty? ? nil : entry.merge(decls_key => kept)
          else
            names.include?(name_of(entry)) ? entry : nil
          end
        end
      end

      def name_of(entry)
        return "" unless entry.is_a?(Hash)

        fn = entry["function"] || entry[:function]
        normalize((fn.is_a?(Hash) ? (fn["name"] || fn[:name]) : nil) || entry["name"] || entry[:name])
      end

      def add_name(names, entry)
        name = name_of(entry)
        names << name unless name.empty?
      end
      private_class_method :add_name

      def normalize(name)
        name.to_s.strip
      end

      # Record the tools of the request about to be sent for `app` in `session`.
      # A request without tools records an empty list, so a call returned from
      # it is refused.
      def record!(session, app, tools)
        store = (Thread.current[STORE_KEY] ||= {})
        key = key_for(session, app)
        store.delete(key)
        store[key] = offered_names(tools).to_a.sort
        store.shift while store.size > MAX_RECORDS
        store[key]
      end

      # The names recorded on this code path for `app` in `session`, or nil.
      def offered(session, app)
        store = Thread.current[STORE_KEY]
        store && store[key_for(session, app)]
      end

      def allowed?(session, app, name)
        names = offered(session, app)
        !names.nil? && names.include?(normalize(name))
      end

      def key_for(session, app)
        [session.object_id, app.to_s]
      end
      private_class_method :key_for

      # nil when the call may run; otherwise the text to return to the model.
      # A tool closed for the chat or not offered by the app's desk
      # (ProgressiveToolManager.withheld_tool_names) is refused even when a
      # request listed it.
      def refusal(session, app, name)
        return nil if allowed?(session, app, name) && !closed?(session, app, name)

        "❌ Unknown tool: #{normalize(name)}. Only the tools provided in this conversation can be called."
      end

      def closed?(session, app, name)
        require_relative "progressive_tool_manager"
        Monadic::Utils::ProgressiveToolManager.withheld_tool_names(session, app: app).include?(normalize(name))
      end
      private_class_method :closed?
    end
  end
end
