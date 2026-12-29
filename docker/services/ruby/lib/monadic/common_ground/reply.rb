# frozen_string_literal: true

module Monadic
  module CommonGround
    # What the reply being written asks to change of what the chat agreed on.
    #
    # The model's call only leaves a list here (take). What becomes of it is
    # settled once, as the reply is kept (seal): each change is made at once,
    # or, when its words may not be the user's own wish, proposed for the user
    # to answer. It may not be when CommonGround.locate doubts them, when the
    # user's message came with something else to read (extras), or when the
    # reply read a text from outside at any time, before the call or after it.
    # A reply that is not kept changes nothing (close).
    module Reply
      # What a call may hold, and how many of a reply's calls are looked at.
      MOST = 4
      REFUSALS = 2
      LIMIT = 1000
      ACTIONS = %w[add replace remove set_purpose clear_purpose propose].freeze
      # What the model names to have it told that it is not kept.
      PERMISSION = 'permission'
      # The actions that keep the quoted sentences as they stand.
      KEEPING = %w[add replace set_purpose].freeze

      # rev: the version of the user's message. It is found by the request it
      # was sent with: its mid is given anew as the request is made.
      # numbers: { 1 => the id of the wish shown under it }; purpose: the id
      # of the purpose shown; hidden: whether something held was not shown;
      # allowed: where in the message the model found permissions, in any of
      # the reply's calls.
      Turn = Struct.new(:chat_id, :request_id, :rev, :numbers, :purpose, :hidden, :extras, :outside, :wanted, :refused, :allowed, keyword_init: true)
      Wanted = Struct.new(:action, :ref, :doubt, :target, :text, keyword_init: true)

      @turns = {}
      @lock = Mutex.new

      module_function

      # The reply request_id to message begins. shown: the entries its model
      # is given; extras: whether the message came with more than its text.
      def begin!(request_id, chat_id:, message:, shown:, messages:, extras: false)
        return unless request_id && CommonGround.user_text?(message)

        wishes = shown.select { |entry| entry.slot == 'item' }
        purpose = shown.find { |entry| entry.slot == 'purpose' }
        turn = Turn.new(chat_id: chat_id, request_id: request_id, rev: message[REV], numbers: wishes.each_with_index.to_h { |entry, i| [i + 1, entry.id] },
                        purpose: purpose&.id, extras: extras, outside: false, refused: 0, allowed: [],
                        hidden: CommonGround.state(messages)[:entries].any? { |entry| entry.slot == 'purpose' && entry.id != purpose&.id })
        @lock.synchronize do
          @turns[request_id] = turn
          @turns.shift while @turns.size > LIMIT
        end
      end

      # The reply read a text that is not the user's.
      def outside!(request_id)
        @lock.synchronize { @turns[request_id]&.outside = true }
      end

      # Whether a change of the model's list says the user allows something:
      # only the app's own buttons do.
      def permission?(change)
        change.is_a?(Hash) && change.transform_keys(&:to_s)['action'] == PERMISSION
      end

      def without_permissions(changes)
        changes.is_a?(Array) ? changes.reject { |change| permission?(change) } : changes
      end

      # The model is no longer given the list its reply began with: what the
      # reply asked, or asks from now on, is not done.
      def void!(request_id)
        @lock.synchronize { @turns[request_id]&.then { |turn| turn.wanted, turn.refused = nil, REFUSALS } }
      end

      # The tools whose results hold only the server's own words, and the
      # state notes each request holds anyway. Any other, one added later
      # too, is taken to give a text to read.
      OWN_WORDS = %w[update_common_ground request_tool remove_from_context clear_context set_conversation_notes].freeze

      def after_tool(name, request_id)
        outside!(request_id) unless OWN_WORDS.include?(name.to_s)
      end

      # Leaves changes (the model's list) for the reply's end. Returns :taken,
      # or why not: :no_message, :again, :form, :quote, :target, :text,
      # :same, :sources, :full, :permission (nothing is left without what is
      # in a permission's sentence), or :over (a wrong quote, and no other call
      # is taken). But for that, all of the list is left, or none of it.
      def take(request_id, changes, messages)
        @lock.synchronize do
          turn = @turns[request_id]
          return :no_message unless turn
          return :again if turn.wanted || turn.refused >= REFUSALS

          wanted = check(turn, changes, messages)
          next turn.wanted = wanted if wanted.is_a?(Array)

          turn.refused += 1
          return wanted == :quote && turn.refused >= REFUSALS ? :over : wanted
        end
        :taken
      end

      # Whether the model found a permission in the message.
      def allowed?(request_id)
        @lock.synchronize { @turns[request_id]&.allowed&.any? } || false
      end

      # The numbers of the changes whose quote is not in the user's message.
      def unquoted(request_id, changes, messages)
        message = @lock.synchronize { @turns[request_id] }&.then { |turn| source(turn, messages) }
        Array(changes).each_with_index.filter_map do |change, i|
          i + 1 unless change.is_a?(Hash) && CommonGround.locate(message, change.transform_keys(&:to_s)['quote'])
        end
      end

      # The changes to keep with the reply's message, once, or nil.
      def seal(request_id, messages)
        turn = @lock.synchronize { @turns.delete(request_id) }
        return nil unless turn&.wanted && source(turn, messages)

        now = Fold.new(messages)
        changes = turn.wanted.filter_map { |wanted| change_of(turn, wanted, now) }
        # A wish whose room would come from one not taken away yet is asked
        # about as well.
        changes = turn.wanted.filter_map { |wanted| change_of(turn, wanted, now, ask: wanted.action == 'add') } unless fits?(changes, now)
        changes.empty? ? nil : changes
      end

      def close(request_id)
        @lock.synchronize { @turns.delete(request_id) }
        nil
      end

      def clear!
        @lock.synchronize { @turns.clear }
      end

      # --- inside ----------------------------------------------------------

      # The user's message, while it is as it was when the reply began.
      def source(turn, messages)
        found = Array(messages).select { |m| m.is_a?(Hash) && m['role'] == 'user' && m['request_id'] == turn.request_id }
        found[0] if found.size == 1 && CommonGround.user_text?(found[0]) && found[0][REV] == turn.rev
      end

      def check(turn, changes, messages)
        message = source(turn, messages)
        return :no_message unless message
        unless changes.is_a?(Array) && changes.size.between?(1, MOST)
          no_more!(turn) if [changes].flatten.any? { |change| permission?(change) }
          return :form
        end

        allowed, left = changes.partition { |change| permission?(change) }
        allowed.map! { |change| CommonGround.locate(message, change.transform_keys(&:to_s)['quote'])&.first }
        turn.allowed |= allowed.compact
        unless allowed.all?
          no_more!(turn)
          return :quote
        end

        wanted = left.map { |change| wanted_of(turn, change, message) }
        refusal = wanted.find { |found| found.is_a?(Symbol) }
        return refusal if refusal

        wanted.reject! { |found| KEEPING.include?(found.action) && turn.allowed.any? { |ref| overlap?(found.ref, ref) } }
        return :permission if wanted.empty?
        return :same if repeated?(wanted)

        now = Fold.new(messages)
        return :sources if wanted.any? { |found| found.action == 'propose' && refs_of(found, now).size > REFS }

        room?(wanted, now) ? wanted : :full
      end

      def wanted_of(turn, change, message)
        return :form unless change.is_a?(Hash)

        given = change.transform_keys(&:to_s)
        action = given['action']
        return :form unless ACTIONS.include?(action)

        ref, doubt = CommonGround.locate(message, given['quote'])
        return :quote unless ref

        target = target_of(turn, action, given['target'])
        return :target if target == :none

        text = CommonGround.clean_field('text', given['text']) if action == 'propose'
        return :text if action == 'propose' && text.nil?

        Wanted.new(action: action, ref: ref, doubt: doubt, target: target, text: text)
      end

      # A permission was named, and where it is cannot be told: a later call
      # could keep its sentence as a wish.
      def no_more!(turn)
        turn.refused = REFUSALS
      end

      def overlap?(one, other)
        one['start'] < other['start'] + other['length'] && other['start'] < one['start'] + one['length']
      end

      # The entry a change is of, by the number shown to the model; nil when
      # it needs none; :none when what it names was not shown.
      def target_of(turn, action, number)
        case action
        when 'set_purpose' then turn.hidden ? :none : turn.purpose
        when 'clear_purpose' then turn.purpose || :none
        when 'add' then number.nil? ? nil : :none
        when 'propose' then number.nil? ? nil : turn.numbers.fetch(number, :none)
        else turn.numbers.fetch(number, :none)
        end
      end

      def repeated?(wanted)
        targets = wanted.filter_map(&:target)
        words = wanted.reject { |w| w.action == 'propose' }.map { |w| [w.ref, w.action.start_with?('remove', 'clear')] }
        targets.uniq.size != targets.size || words.uniq.size != words.size ||
          wanted.count { |w| w.action == 'set_purpose' } > 1 || wanted.count { |w| w.action == 'propose' } > 1
      end

      def room?(wanted, now)
        more = wanted.count { |w| w.action == 'add' || (w.action == 'propose' && w.target.nil?) }
        less = wanted.count { |w| w.action == 'remove' }
        now.count('item') + more - less <= ITEMS || more.zero?
      end

      # Whether the wishes fit by the changes made at once alone.
      def fits?(changes, now)
        more = changes.count { |change| change['op'] == 'put' && change['slot'] == 'item' && !change['replaces'] }
        less = changes.count { |change| change['stops'] || (change['op'] == 'remove' && now.entry(change['id']).slot == 'item') }
        more.zero? || now.count('item') + more - less <= ITEMS
      end

      def change_of(turn, wanted, now, ask: false)
        return nil if wanted.target && !now.entry(wanted.target)

        ask ||= turn.extras || turn.outside || !wanted.doubt.nil?
        base = { 'cid' => CommonGround.new_id }
        case wanted.action
        when 'remove', 'clear_purpose'
          return base.merge('op' => 'remove', 'id' => wanted.target) unless ask

          base.merge('op' => 'propose', 'id' => CommonGround.new_id, 'slot' => wanted.action == 'remove' ? 'item' : 'purpose',
                     'ref' => wanted.ref, 'takes' => wanted.target)
        when 'propose'
          base.merge('op' => 'propose', 'id' => CommonGround.new_id, 'slot' => 'item', 'text' => wanted.text,
                     'refs' => refs_of(wanted, now), (ask ? 'replaces' : 'stops') => wanted.target).compact
        else
          base.merge('op' => ask ? 'propose' : 'put', 'id' => CommonGround.new_id, 'slot' => wanted.action == 'set_purpose' ? 'purpose' : 'item',
                     'ref' => wanted.ref, 'replaces' => wanted.target).compact
        end
      end

      # What the model's words were made from: the user's now, and those of
      # the entry they would take the place of.
      def refs_of(wanted, now)
        earlier = wanted.target ? now.entry(wanted.target) : nil
        [wanted.ref, *(earlier&.refs || [earlier&.ref].compact)].map { |ref| ref.slice('mid', 'rev') }.uniq { |ref| ref['mid'] }
      end
    end
  end
end
