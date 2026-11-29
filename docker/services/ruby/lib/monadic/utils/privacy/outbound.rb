# frozen_string_literal: true

require 'json'
require_relative 'refused'
require_relative 'word_forms'
require_relative 'word_table'
require_relative 'words'

module Monadic
  module Utils
    module Privacy
      # The words a chat hides, read from its session, and what finds them in
      # text or labels them.
      #
      # The session of a real chat is a Rack session object, not a Hash, so it
      # is read by key, never by class.
      module Outbound
        # Given as the session by a caller that does not act for a chat (the
        # MCP server, which has its own masking). Only this says so: a missing
        # session (nil) is refused, so one argument lost on the way to here
        # cannot send unmasked text.
        NOT_FOR_A_CHAT = :not_for_a_chat

        module_function

        # Raises Refused, so that nothing is sent, when the chat's session is
        # missing or cannot be read (such as an empty stand-in, given where
        # the session was not available).
        def chat_session!(session)
          return if session.equal?(NOT_FOR_A_CHAT)
          raise Refused, "the chat's session was not given" if session.nil?
          raise Refused, "the chat's session could not be read" unless chat_session?(session)
        end

        # Whether the chat has words to hide.
        def marked_terms?(session)
          !terms_of(session).empty?
        end

        # The active words of the chat's word table.
        def terms_of(session)
          return [] unless session.respond_to?(:key?) && Words.marked?(session)

          Words.active_of(session)
        end

        PLACEHOLDER = /<<[A-Z_]+_\d+>>/

        JSON_DEPTH = WordTable::JSON_DEPTH

        # A string that is JSON (an object, an array or a string value), as
        # what it decodes to; nil when it is not JSON (WordTable.json_value).
        # JSON nested too deeply to be read is Refused.
        def json_value(text)
          WordTable.json_value(text)
        rescue WordTable::TooLarge => e
          raise Refused, e.message
        end

        # Whether text still holds one of the words, however written
        # (WordForms), placeholders aside (a word such as "PERSON" is not
        # found in <<PERSON_1>>).
        def holds_word?(text, words)
          # A mark that is neither a letter, a separator nor unseen, so that
          # the text on each side of a placeholder does not join.
          plain = text.gsub(PLACEHOLDER, "\uFFFC")
          # A word is also found written as inside JSON ("A\"B" for A"B), as
          # when a JSON fragment sits in the middle of a text.
          WordForms.holds?(plain, words) || words.any? { |w| plain.include?(w.to_json[1..-2]) }
        end

        # How a hidden word is read out: by its placeholder's type and number
        # ("<<PERSON_1>>" as "PERSON 1").
        def spoken_label(type, number)
          "#{type.tr('_', ' ')} #{number}"
        end

        # text with each of the originals replaced by its label, where the
        # occurrences overlap replaced as one (the label of the longest
        # original there), so no character of an original is left out because
        # a longer one was replaced first. entries: [[original, label], ...]
        def replace_union(text, entries)
          spans = []
          entries.each do |original, label|
            next if original.to_s.empty?

            start = text.index(original)
            while start
              spans << [start, start + original.length, label, original.length]
              start = text.index(original, start + 1)
            end
          end
          # Never inside a placeholder already there (a word such as "PERSON"
          # is not replaced in <<PERSON_1>>).
          taken = []
          text.scan(PLACEHOLDER) { taken << [Regexp.last_match.begin(0), Regexp.last_match.end(0)] }
          spans.reject! { |s, e, _, _| taken.any? { |ts, te| s < te && e > ts } }
          return text if spans.empty?

          groups = []
          spans.sort_by { |s, e, _, len| [s, -len, e] }.each do |span|
            if groups.any? && span[0] < groups.last[:end]
              group = groups.last
              group[:end] = [group[:end], span[1]].max
              group[:label] = span[2] if span[3] > group[:len]
              group[:len] = [group[:len], span[3]].max
            else
              groups << { start: span[0], end: span[1], label: span[2], len: span[3] }
            end
          end
          out = +''
          cursor = 0
          groups.each do |g|
            out << text[cursor...g[:start]] << g[:label]
            cursor = g[:end]
          end
          out << text[cursor..]
        end

        # What a chat's session holds from its connection on (a stand-in for a
        # session that was not available holds none of them).
        CHAT_KEYS = %i[parameters messages chat_id _ws_generation].freeze

        # A session that belongs to a chat: readable by key, with any of them.
        def chat_session?(session)
          session.respond_to?(:key?) && session.respond_to?(:[]) &&
            CHAT_KEYS.any? { |key| session.key?(key) || session.key?(key.to_s) }
        end
      end
    end
  end
end
