# frozen_string_literal: true

require 'securerandom'
require_relative 'workspace/erased_text'

module Monadic
  # What a chat has agreed on for its next replies (shown as "Common Ground"):
  # one purpose and a few standing wishes, each the user's own words or
  # words of the model the user accepted.
  #
  # A message keeps the changes made with it (KEY): a reply the ones the
  # model made, the last message of the chat the ones the user made by a
  # button. What holds now is made from the changes of the messages left in
  # the chat (state), and from nothing else.
  #
  # The user's words are not copied. An entry names where they are (ref: a
  # user message, the version of its text, a start and a length in
  # characters), and they are read there each time:
  # - the message is gone, or its text was removed: the entry is gone;
  # - its text was edited since (REV): the entry waits for the user;
  # - it was read from a file: the entry waits for the user.
  # Words of the model are kept in one place, the change that proposed them.
  module CommonGround
    SETTING = 'common_ground'
    KEY = 'ground_changes'
    # The version of a message's text: absent until it is edited.
    REV = 'text_rev'
    ITEMS = 5
    LENGTH = 500
    # The messages words of the model can be made from.
    REFS = 20
    # The changes a message can hold (the model makes MADE of them at most).
    MADE = 8
    CHANGES = 200
    ROOM = { 'item' => ITEMS, 'purpose' => 1 }.freeze
    SLOTS = ROOM.keys.freeze
    ID = /\A[a-z0-9_]{1,32}\z/
    TEXT_ID = /\A[^\s]{1,64}\z/
    # The fields of each change, besides "op" and "cid".
    FORMS = {
      'put' => %w[id slot ref text refs replaces held],
      'propose' => %w[id slot ref text refs replaces stops takes lapsed],
      'remove' => %w[id],
      'undo' => %w[target],
      'accept' => %w[target],
      'decline' => %w[target],
      'confirm' => %w[id ref refs],
      'drop' => %w[id]
    }.freeze
    IDS = %w[id target replaces stops takes].freeze

    # An entry with what it reads as now. status: 'active', 'edited' (its
    # source was edited) or 'file' (read from a file); text: its words, for
    # an edited one the words it could go on with, or nil.
    Entry = Struct.new(:id, :slot, :text, :status, :mid, :ref, :refs, keyword_init: true)

    module_function

    def new_id
      SecureRandom.alphanumeric(12).downcase
    end

    # --- reading -----------------------------------------------------------

    # Whether the chats of an app keep what was agreed on: its definition
    # says so.
    def kept_in?(app_name)
      app = defined?(::APPS) && ::APPS.respond_to?(:[]) ? ::APPS[app_name.to_s] : nil
      settings = app.respond_to?(:settings) ? app.settings : nil
      return false unless settings.respond_to?(:[])

      [settings[SETTING], settings[SETTING.to_sym]].include?(true)
    end

    # What the messages leave: { entries: [Entry], proposals: [{ cid:, text:,
    # was:, slot:, mid:, stopped:, undoable: }], undoable: [cid] }, entries in
    # the order they were made. stopped: was no longer holds; undoable: it can
    # be put back. text: the words a proposal would add, nil for one that only takes
    # words away; was: the words it takes, or took, away.
    def state(messages)
      fold = Fold.new(messages)
      { entries: fold.entries, proposals: fold.proposals, undoable: fold.undoable }
    end

    # The entries the next reply is given.
    def active(messages)
      state(messages)[:entries].select { |entry| entry.status == 'active' }
    end

    # The words that would hold again if only kept were left of messages.
    def revived(messages, kept)
      now = active(messages).map { |entry| [entry.id, entry.text] }
      active(kept).reject { |entry| now.include?([entry.id, entry.text]) }.map(&:text)
    end

    # --- where the words are -----------------------------------------------

    # The whole sentences of message (a user's) that hold quote: [ref, doubt].
    # doubt: :hidden when it holds characters that are not seen, :pasted when they may be someone else's words (in a code block,
    # a quoted line or quotation marks, or in a long message), :cut when
    # what they depend on may be beside them, or nil. nil when the quote is
    # not there, is there more than once, or the sentences are too long.
    PASTED_LENGTH = 1_000
    def locate(message, quote)
      return nil unless user_text?(message) && quote.is_a?(String) && !quote.strip.empty?

      text = message['text']
      words = quote.strip
      at = text.index(words)
      return nil if at.nil? || text.index(words, at + 1)

      from, to = sentences(text, at, at + words.length)
      return nil if from.nil? || to - from > LENGTH

      ref = { 'mid' => message['mid'], 'start' => from, 'length' => to - from }
      ref['rev'] = message[REV] if message[REV]
      ref['whole'] = true if text[from...to] == text.strip
      doubt = if text[from...to].match?(HIDDEN) then :hidden
              elsif text.length > PASTED_LENGTH || quoted?(text, from, to) || within_marks?(text, at, at + words.length) then :pasted
              elsif lines_added?(text[from...at], text[(at + words.length)...to]) || cut?(text, from, to) then :cut
              end
      [ref, doubt]
    end

    # The range from..to widened to where sentences begin and end, or nil
    # when that is not within NEAR characters. A line
    # that ends does not end a sentence (a list goes with the line above it),
    # an empty line does; nor does the full stop of a common abbreviation, or
    # one inside marks the text goes on after.
    NEAR = LENGTH + 100
    CLOSING = %q{["'”’」』）)\]]}
    SENTENCE_END = /(?:[。！？!?]++|(?<!\b[eE]\.g|\b[iI]\.e|\bvs|\bcf|\bDr|\bMr|\bMrs|\bMs|\bProf)\.(?=\s|#{CLOSING}|\z))(?:#{CLOSING}++(?=\s|\z)|(?!#{CLOSING}))|\n[ \t]*\n/
    # A sentence's end, or the number of a line of a list, whose full stop is
    # none; and what a line of a list begins with.
    STOP = /(?<number>^[ \t]*\d{1,3}\.)|#{SENTENCE_END}/
    LIST_MARK = /\A(?:[-*+•・‣]\s|・|[(（]?[\w０-９]{1,3}[.)）．]\s*|[①-⑳])/
    def sentences(text, from, to)
      # Only what is near: farther ends would make the range too long.
      left = [from - NEAR, 0].max
      near = text[left...(to + NEAR)]
      start = left.zero? ? 0 : nil
      near.to_enum(:scan, STOP).each do
        next if Regexp.last_match[:number]

        stop = left + Regexp.last_match.end(0)
        if stop <= from
          start = stop
        elsif stop >= to
          return start && trim(text, start, stop)
        end
      end
      trim(text, start, text.length) if start && left + near.length == text.length
    end

    def trim(text, from, to)
      from += 1 while from < to && text[from].match?(/\s/)
      to -= 1 while to > from && text[to - 1].match?(/\s/)
      [from, to]
    end

    def quoted?(text, from, to)
      return true if text[0...from].scan('```').size.odd? || text[from...to].include?('```')

      line = (from.zero? ? nil : text.rindex("\n", from - 1))
      text[(line ? line + 1 : 0)...to].lines.any? { |l| l.lstrip.start_with?('>') }
    end

    # Characters that are not seen, or turn the direction of others: what is
    # shown beside a button would not be what the model is given. (The joiner
    # of emoji is not one.)
    HIDDEN = /[\u0000-\u0008\u000B-\u001F\u007F-\u009F\u00AD\u061C\u180E\u200B\u200C\u200E\u200F\u202A-\u202E\u2060-\u206F\uFEFF\u{E0000}-\u{E0FFF}]/

    # Whether from..to is in quotation marks of the text, or is all of what
    # they hold with the marks themselves.
    MARKS = /「[^」]*(?:」|\z)|『[^』]*(?:』|\z)|“[^”]*(?:”|\z)|"[^"]*(?:"|\z)/
    def within_marks?(text, from, to)
      text.to_enum(:scan, MARKS).any? do
        found = Regexp.last_match
        found.begin(0) <= from && to <= found.end(0)
      end
    end

    # Whether lines beside the quote were taken with it: they may be what it
    # depends on, or something else the user asked.
    def lines_added?(before, after)
      before.include?("\n") || after.include?("\n")
    end

    # Whether what is before or after from..to may belong with it: a full
    # stop of an abbreviation, a line that leads to what follows it, the
    # rest of a list, or a sentence that goes on.
    ABBREVIATION = /(?:\b(?:[a-z]\.)+[a-z]|\b(?:dr|mr|mrs|ms|prof|st|vs|etc|cf|no|fig|eq|inc|jr|sr))\.\z/i
    def cut?(text, from, to)
      before = text[0...from]
      ended = before.rstrip
      after = text[to..]
      words = text[from...to]
      ended.match?(ABBREVIATION) || ended.match?(/[:：,、]\z/) || after.match?(/\A\s*(?:と|って)/) ||
        (words.match?(ABBREVIATION) && !after.strip.empty?) || (!ended.empty? && words.match?(LIST_MARK))
    end

    def user_text?(message)
      message.is_a?(Hash) && message['role'] == 'user' && message['text'].is_a?(String) &&
        !Workspace::ErasedText.erased?(message)
    end

    # --- when a text changes -----------------------------------------------

    # message's text was changed by the user. What was read in it waits, and
    # where it was read is no longer kept; a proposal of an edited reply that
    # was not answered lapses.
    def edited!(messages, message)
      message[REV] = new_id
      each_change(messages) { |change| forget_place!(change['ref'], [message['mid']]) }
      lapse!(messages, [message['mid']])
    end

    # The texts of mids were removed: neither where words were read in them
    # nor words of the model made from them, or shown with them, stay. The
    # user's own words accepted by a reply stay when only the reply's go.
    def erased!(messages, mids)
      lapse!(messages, mids)
      each_change(messages) do |change, holder|
        forget_place!(change['ref'], mids)
        change.delete('text') if mids.include?(holder['mid']) || Array(change['refs']).any? { |ref| mids.include?(ref['mid']) }
      end
    end

    def lapse!(messages, mids)
      accepted = each_change(messages).filter_map { |change, _| change['target'] if change['op'] == 'accept' }
      # As the chat stood with the message: what a later turn took back holds
      # again when that turn is deleted.
      last = messages.rindex { |m| m.is_a?(Hash) && mids.include?(m['mid']) }
      now = Fold.new(messages.first(last.to_i + 1))
      each_change(messages) do |change, holder|
        next unless change['op'] == 'propose' && mids.include?(holder['mid'])

        taken = accepted.include?(change['cid'])
        change['lapsed'] = true unless taken
        change.delete('text') unless taken && !now.undone?(change['cid'])
      end
    end

    def forget_place!(ref, mids)
      return unless ref && mids.include?(ref['mid'])

      ref.delete('start')
      ref.delete('length')
    end

    def each_change(messages)
      return enum_for(:each_change, messages) unless block_given?

      Array(messages).each do |message|
        next unless message.is_a?(Hash)

        Array(message[KEY]).each { |change| yield change, message if change.is_a?(Hash) }
      end
    end

    # The message as the page is given it: what was agreed on goes to it
    # apart, as it reads now.
    def without(message)
      message.is_a?(Hash) && (message.key?(KEY) || message.key?(REV)) ? message.except(KEY, REV) : message
    end

    # --- what the user does by a button ------------------------------------

    # The change a button makes, or nil when it does not apply to what holds
    # now. target: the change to take back or the proposal answered (undo,
    # accept, decline), or the entry (confirm, drop). The caller keeps it
    # with the last message (add!).
    def answer(messages, op, target)
      now = Fold.new(messages)
      change = { 'op' => op, 'cid' => new_id }
      case op
      when 'undo' then change.merge('target' => target) if now.undoable.include?(target)
      when 'decline' then change.merge('target' => target) if now.open?(target)
      when 'accept' then change.merge('target' => target) if now.acceptable?(target)
      when 'drop' then change.merge('id' => target) if now.entry(target)
      when 'confirm' then confirmation(messages, change, now.entry(target))
      end
    end

    def confirmation(messages, change, entry)
      return nil unless entry && entry.text && entry.status != 'active'

      change['id'] = entry.id
      # The texts it was made from, as they are when the user confirms it.
      change['refs'] = entry.refs.map { |ref| version(messages, ref['mid']) } if entry.refs
      return change unless entry.status == 'edited' && entry.ref

      ref, = locate(messages.find { |m| m.is_a?(Hash) && m['mid'] == entry.ref['mid'] }, entry.text)
      ref && change.merge('ref' => ref)
    end

    def version(messages, mid)
      { 'mid' => mid, 'rev' => messages.find { |m| m.is_a?(Hash) && m['mid'] == mid }[REV] }.compact
    end

    # Keeps change with message. false when the message can hold no more.
    def add!(message, change)
      list = Array(message[KEY])
      return false if list.size >= CHANGES

      message[KEY] = list + [change]
      true
    end

    # --- the form ----------------------------------------------------------

    # The changes of a message in their checked form (copies), or nil: one
    # that does not fit leaves them all out.
    def clean(list)
      return nil unless list.is_a?(Array) && !list.empty? && list.size <= CHANGES

      kept = list.map { |change| clean_change(change) }
      kept unless kept.any?(&:nil?)
    end

    def clean_change(change)
      return nil unless change.is_a?(Hash)

      given = change.transform_keys(&:to_s)
      fields = FORMS[given['op']]
      return nil unless fields && id?(given['cid'])

      out = { 'op' => given['op'], 'cid' => given['cid'] }
      fields.each do |field|
        next if given[field].nil?

        out[field] = clean_field(field, given[field])
        return nil if out[field].nil?
      end
      out if whole_form?(out)
    end

    def clean_field(field, value)
      case field
      when *IDS then value if id?(value)
      when 'slot' then value if SLOTS.include?(value)
      when 'held', 'lapsed' then true if value == true
      when 'text' then value.dup if value.is_a?(String) && value.valid_encoding? && !value.strip.empty? && value.length <= LENGTH && !value.match?(HIDDEN)
      when 'ref' then clean_ref(value)
      when 'refs'
        refs = value.is_a?(Array) && value.size.between?(1, REFS) ? value.map { |ref| clean_ref(ref)&.slice('mid', 'rev') } : [nil]
        refs unless refs.any?(&:nil?)
      end
    end

    def clean_ref(value)
      return nil unless value.is_a?(Hash)

      ref = value.transform_keys(&:to_s)
      return nil unless ref['mid'].is_a?(String) && TEXT_ID.match?(ref['mid']) && (ref['rev'].nil? || id?(ref['rev']))

      out = ref.slice('mid', 'rev').compact
      out['whole'] = true if ref['whole'] == true
      place = ref.values_at('start', 'length')
      return out if place.all?(&:nil?)
      return nil unless place.all?(Integer) && place[0] >= 0 && place[1].between?(1, LENGTH)

      out.merge('start' => place[0], 'length' => place[1])
    end

    # The fields a change cannot be without. Words of the model come with
    # what they were made from (refs), and may have been removed; the user's
    # own (ref) are never written out.
    def whole_form?(change)
      return false if change['text'] && !change['refs']

      case change['op']
      when 'put', 'propose' then change['id'] && change['slot'] && (change['ref'].nil? ^ change['refs'].nil?)
      when 'remove', 'drop', 'confirm' then change['id']
      else change['target']
      end
    end

    def id?(value)
      value.is_a?(String) && ID.match?(value)
    end

    # --- a chat read from a file -------------------------------------------

    # What holds at the end of a file's messages (changed in place) waits for
    # the user in the chat made from it. How it came to hold is the file's,
    # and answers nothing here.
    def import!(messages)
      left = Fold.new(messages).kept.group_by { |change| change['slot'] }.flat_map { |slot, all| all.first(ROOM[slot]) }
      each_message(messages) do |message|
        message.delete(KEY)
        message.delete(REV)
      end
      left.each do |change|
        [change['ref'], *change['refs']].compact.each { |ref| ref.delete('rev') }
        # Words of the model stay with the reply they were shown in.
        by = change.delete('by')
        source = change['ref'] ? change['ref']['mid'] : by
        holder = messages.find { |m| m.is_a?(Hash) && m['mid'] == source }
        add!(holder, change.merge('op' => 'put', 'cid' => new_id, 'held' => true))
      end
    end

    def each_message(messages, &block)
      Array(messages).grep(Hash).each(&block)
    end
  end
end

require_relative 'common_ground/fold'
require_relative 'common_ground/reply'
require_relative 'common_ground/prompt'
require_relative 'common_ground/view'
