# frozen_string_literal: true

module Monadic
  module CommonGround
    # The changes of a chat's messages, taken in order.
    class Fold
      def initialize(messages)
        list = Array(messages).grep(Hash)
        @messages = list.group_by { |m| m['mid'] }
        @held = {}      # id => the change it holds by ("put" form)
        @last = {}      # id => the change that touched it last
        @before = {}    # cid => { id => [held, last] } before that change
        @proposed = {}  # cid => the proposal
        @waiting = {}   # cid => true: not answered, and no message sent since
        @was = {}       # cid => the words a proposal stopped
        @made = {}      # cid => the change of a reply that took effect
        @undone = {}    # cid => true: taken back
        list.each do |message|
          @waiting.clear if message['role'] == 'user'
          Array(CommonGround.clean(message[KEY])).each { |change| take(change, message) }
        end
      end

      # The entries that hold or wait, as they read now.
      def entries
        @held.values.filter_map { |change| read(change) }
      end

      def entry(id)
        @held[id] && read(@held[id])
      end

      def count(slot)
        @held.values.count { |held| held['slot'] == slot && read(held) }
      end

      # What holds now in the form it is kept in, of entries whose words are
      # where they were read.
      def kept
        @held.values.select { |change| %w[active file].include?(read(change)&.status) }
             .map { |change| change.slice('id', 'slot', 'ref', 'text', 'refs', 'by') }
      end

      def proposals
        @waiting.keys.filter_map do |cid|
          change = @proposed[cid]
          found = read(change)
          next unless found&.status == 'active' && aimed?(change)

          { cid: cid, text: (found.text unless change['takes']), was: @was[cid] || entry(change['takes'] || change['replaces'])&.text,
            slot: found.slot, mid: change['by'], stopped: (true if @was[cid]), undoable: (true if @was[cid] && undoable.include?(cid)) }.compact
        end
      end

      # What replies changed that can be taken back: { cid:, text: the words
      # now, was: those before, slot:, mid: }.
      def made
        undoable.filter_map do |cid|
          change = @made[cid]
          next if change.nil? || open?(cid)

          # What waits for the user is in the list only.
          now = entry(change['id'])
          next if now && now.status != 'active'

          was = @before[cid].values.filter_map { |held, _| held && read(held)&.text }.first
          text = change['takes'] || change['op'] == 'remove' ? nil : now&.text
          { cid: cid, text: text, was: was, slot: change['slot'], mid: change['by'] }.compact if text || was
        end
      end

      def open?(cid)
        @waiting.key?(cid)
      end

      def undone?(cid)
        @undone.key?(cid)
      end

      def acceptable?(cid)
        open?(cid) && read(@proposed[cid])&.status == 'active' && aimed?(@proposed[cid]) && fits?(with(@proposed[cid]))
      end

      # Whether what change puts fits beside what holds.
      def room?(change)
        fits?(with(change))
      end

      # The changes that can be taken back: nothing they touched was changed
      # after them, and what they took away still fits.
      def undoable
        @before.select { |cid, touched| touched.keys.all? { |id| @last[id] == cid } && fits?(without(touched)) }.keys
      end

      private

      # Whether what a proposal would take the place of, or take away, is
      # there as it was proposed.
      def aimed?(change)
        change.values_at('takes', 'replaces').compact.all? { |id| entry(id)&.status == 'active' }
      end

      # What would hold with change put, and without what a change touched.
      def with(change)
        return @held.except(change['takes']).values if change['takes']

        @held.values.reject { |held| replaced?(held, change) } + [change]
      end

      def without(touched)
        @held.except(*touched.keys).values + touched.values.filter_map(&:first)
      end

      def fits?(changes)
        changes.select { |change| read(change) }.map { |change| change['slot'] }.tally.all? { |slot, count| count <= ROOM[slot] }
      end

      def replaced?(held, change)
        [change['id'], change['replaces']].include?(held['id']) || (change['slot'] == 'purpose' && held['slot'] == 'purpose')
      end

      def take(change, message)
        cid = change['cid']
        change = change.merge('by' => message['mid'])
        @made[cid] = change if %w[put propose remove].include?(change['op'])
        case change['op']
        when 'put' then put(cid, change)
        when 'propose'
          @proposed[cid] = change
          @waiting[cid] = true unless change['lapsed']
          if @held.key?(change['stops'])
            @was[cid] = entry(change['stops'])&.text
            touch(cid, change['stops']) { @held.delete(change['stops']) }
          end
        when 'remove', 'drop'
          touch(cid, change['id']) { @held.delete(change['id']) } if @held.key?(change['id'])
        when 'accept' then accept(change['target']) if @waiting.delete(change['target'])
        when 'decline' then @waiting.delete(change['target'])
        when 'confirm' then confirm(cid, change)
        when 'undo' then undo(change['target'])
        end
      end

      def accept(cid)
        change = @proposed[cid]
        return put(cid, change) unless change['takes']

        touch(cid, change['takes']) { @held.delete(change['takes']) } if @held.key?(change['takes'])
      end

      def put(cid, change)
        gone = @held.values.select { |held| replaced?(held, change) }.map { |held| held['id'] } - [change['id']]
        gone.each { |id| touch(cid, id) { @held.delete(id) } }
        touch(cid, change['id']) { @held[change['id']] = change }
      end

      def confirm(cid, change)
        held = @held[change['id']]
        return unless held

        fresh = held.except('held')
        fresh['ref'] = change['ref'] if change['ref'] && held['ref'] && change['ref']['mid'] == held['ref']['mid']
        fresh['refs'] = change['refs'] if held['refs'] && mids(change['refs']) == mids(held['refs'])
        touch(cid, change['id']) { @held[change['id']] = fresh }
      end

      def touch(cid, id)
        was = @held[id]
        (@before[cid] ||= {})[id] ||= [was, @last[id]]
        yield
        @last[id] = cid
        changed!(id, was)
      end

      # The entry is another one now than was: a proposal about it is over,
      # and with a purpose any proposal of one.
      def changed!(id, was)
        purpose = [was, @held[id]].compact.any? { |held| held['slot'] == 'purpose' }
        @waiting.delete_if do |cid, _|
          change = @proposed[cid]
          change.values_at('takes', 'replaces').include?(id) || (purpose && change['slot'] == 'purpose')
        end
      end

      def undo(cid)
        return unless undoable.include?(cid)

        @before.delete(cid).each do |id, (held, last)|
          was = @held[id]
          held ? @held[id] = held : @held.delete(id)
          last ? @last[id] = last : @last.delete(id)
          changed!(id, was)
        end
        @waiting.delete(cid)
        @undone[cid] = true
      end

      def read(change)
        ref = change['ref']
        sources = (ref ? [ref] : change['refs']).map { |source| [source, source_of(source['mid'])] }
        return nil if sources.any? { |_, message| message.nil? }

        edited = sources.any? { |source, message| source['rev'] != message[REV] }
        text = ref ? words(ref, sources[0][1]['text'], edited) : change['text']
        return nil if text.nil? && !(ref && edited)

        status = if edited then 'edited'
                 elsif change['held'] then 'file'
                 else 'active'
                 end
        Entry.new(id: change['id'], slot: change['slot'], text: text, status: status, mid: change['by'], ref: ref, refs: change['refs'])
      end

      # The words at ref; of an edited message its whole text when that is
      # what was read before, as nothing else tells which words they are now.
      def words(ref, text, edited)
        if edited
          whole = text.strip
          return ref['whole'] && whole.length.between?(1, LENGTH) ? whole : nil
        end
        return nil unless ref['start'] && ref['start'] + ref['length'] <= text.length

        text[ref['start'], ref['length']]
      end

      # The one user message with mid that has a text.
      def source_of(mid)
        found = @messages[mid]
        found[0] if found&.size == 1 && CommonGround.user_text?(found[0])
      end

      def mids(refs)
        Array(refs).map { |ref| ref['mid'] }.sort
      end
    end
  end
end
