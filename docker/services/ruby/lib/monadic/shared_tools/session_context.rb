# frozen_string_literal: true

# Session Context Management Tools for Monadic Chat
#
# What a conversational app keeps of the conversation: topics, people and
# notes, each an item of the app's state (Monadic::TurnState), so deleting
# the turn that added or removed one takes that change back. The state is
# kept as a page in the chat's folder for the model (Monadic::TurnState::Notes),
# not put on the work screen.
#
# Usage in MDSL:
#   tools do
#     import_shared_tools :session_context, visibility: "always"
#   end

require_relative '../turn_state'
require_relative '../turn_state/keeper'

module MonadicSharedTools
  module SessionContext
    include MonadicHelper

    FIELDS = %w[topics people notes].freeze

    # Get current context from session
    #
    # @return [Hash] Current context with topics, people, notes
    # @example
    #   get_context
    #   # => {
    #   #      success: true,
    #   #      context: {
    #   #        topics: ["AI", "Ruby programming"],
    #   #        people: ["John - project manager"],
    #   #        notes: ["Meeting scheduled for Friday"]
    #   #      }
    #   #    }
    def get_context(session: nil)
      session ||= @session || Thread.current[:session]
      { success: true, context: context_texts(session) }
    end

    # Update context with new information
    # Merges with existing context (additive by default)
    #
    # @param topics [Array<String>, nil] Topics to add
    # @param people [Array<String>, nil] People to add
    # @param notes [Array<String>, nil] Notes to add
    # @param replace [Boolean] If true, the three fields hold what is given and nothing else (default: false)
    # @return [Hash] Updated context
    # @example
    #   update_context(topics: ["Machine Learning"], notes: ["User prefers Python"])
    #   # => { success: true, context: { topics: [...], people: [...], notes: [...] } }
    def update_context(topics: nil, people: nil, notes: nil, replace: false, session: nil)
      given = context_given(topics, people, notes)

      changed_context(session, replace ? "replaced" : "merged") do |now|
        FIELDS.flat_map do |field|
          added = (given[field] - now[field]).map { |text| context_change(field, text, 'set') }
          left_out = replace ? (now[field] - given[field]).map { |text| context_change(field, text, 'remove') } : []
          added + left_out
        end
      end
    end

    # Remove specific items from context
    #
    # @param topics [Array<String>, nil] Topics to remove
    # @param people [Array<String>, nil] People to remove
    # @param notes [Array<String>, nil] Notes to remove
    # @return [Hash] Updated context
    # An item is named by its text, or a person by the name before " - ".
    # The items removed are those stored (by their own ids); what names none
    # is said, and nothing at all removed is not a success.
    def remove_from_context(topics: nil, people: nil, notes: nil, session: nil)
      session ||= @session || Thread.current[:session]
      given = context_given(topics, people, notes)
      Monadic::TurnState::Keeper.removing!(session)
      not_found = []
      result = changed_context(session, "removed") do |_now|
        FIELDS.flat_map do |field|
          items = Monadic::TurnState.items(session, field)
          given[field].flat_map do |text|
            found = items.select { |item| names_item?(field, item[:data].to_s, text) }
            not_found << text if found.empty?
            found.map { |item| item_removal(field, item[:id]) }
          end
        end.uniq
      end
      return result if not_found.empty? || !result[:success]

      removed_any = not_found.size < given.values.sum(&:size)
      result.merge(success: removed_any, not_found: not_found,
                   error: removed_any ? nil : "No note matched #{not_found.inspect}; nothing was removed.").compact
    end

    # Clear all context
    #
    # @return [Hash] Empty context confirmation
    def clear_context(session: nil)
      session ||= @session || Thread.current[:session]
      Monadic::TurnState::Keeper.removing!(session)
      changed_context(session, "cleared") do |_now|
        FIELDS.flat_map { |field| Monadic::TurnState.items(session, field).map { |item| item_removal(field, item[:id]) } }
      end
    end

    # Switches the chat's notes on or off, in an app that adds them itself
    # after each reply (Monadic::TurnState::Keeper): off until the user
    # asks for notes. Switching off keeps what was noted, and lets go of
    # what was still to be added.
    def set_conversation_notes(on: nil, session: nil)
      session ||= @session || Thread.current[:session]
      keeper = Monadic::TurnState::Keeper
      return { success: false, error: "Nothing was changed: this app keeps no notes of its own." } unless keeper.app_keeps?(session)
      return { success: false, error: "Nothing was changed: `on` must be true or false." } unless [true, false].include?(on)

      if on
        Monadic::TurnState.set_value(session, keeper::ON_KEY, true)
        keeper.quiet!(session)
      else
        keeper.removing!(session)
        Monadic::TurnState.remove_value(session, keeper::ON_KEY) if keeper.on?(session)
      end
      { success: true, notes: on ? "on" : "off", context: context_texts(session) }
    rescue Monadic::TurnState::Refused => e
      { success: false, error: "Nothing was changed: #{e.message}." }
    end

    private

    # What the model is given of the context with each request, as
    # get_context returns it (Monadic::TurnState::ModelState). An app that
    # keeps the context for its own use (DSL visibility "internal") names no
    # load tool: the model has none. Nothing while its notes are off and
    # none were kept.
    def state_for_model(session)
      keeper = Monadic::TurnState::Keeper
      return nil if keeper.app_keeps?(session) && !keeper.on?(session) && context_texts(session).values.all?(&:empty?)

      internal = respond_to?(:settings) && settings.respond_to?(:[]) &&
                 Array(settings[:internal_tool_names]).include?("get_context")
      { data: context_texts(session), load_tool: internal ? nil : "get_context" }
    end

    # The page that shows the context on the work screen.
    def state_notes
      { title: "Context", lists: { "topics" => { label: "Topics" }, "people" => { label: "People" },
                                   "notes" => { label: "Notes" } } }
    end

    def context_texts(session)
      FIELDS.to_h { |field| [field, Monadic::TurnState.items(session, field).map { |item| item[:data] }] }
    end

    def context_given(topics, people, notes)
      { "topics" => topics, "people" => people, "notes" => notes }.transform_values do |value|
        Array(value).map { |text| text.to_s.strip }.reject(&:empty?).uniq
      end
    end

    def names_item?(field, data, text)
      return true if data == text

      field == "people" && data.split(" - ", 2).first.to_s.strip == text.split(" - ", 2).first.to_s.strip
    end

    def item_removal(field, id)
      { 'kind' => 'item', 'collection' => field, 'id' => id, 'op' => 'remove' }
    end

    # A text is the same item wherever it is added again.
    def context_change(field, text, op)
      change = { 'kind' => 'item', 'collection' => field, 'id' => Monadic::TurnState.text_id(text), 'op' => op }
      op == 'set' ? change.merge('data' => text) : change
    end

    # One tool call's changes to the context, made together or not at all,
    # and what the model is told of it.
    def changed_context(session, action)
      session ||= @session || Thread.current[:session]
      changes = yield(context_texts(session))
      Monadic::TurnState.change_all!(session, changes) unless changes.empty?
      { success: true, action: action, context: context_texts(session) }
    rescue Monadic::TurnState::Refused => e
      { success: false, error: "Nothing was changed: #{e.message}." }
    end
  end
end
