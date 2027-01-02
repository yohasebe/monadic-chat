# frozen_string_literal: true

require 'digest'
require 'json'

module Monadic
  module SecondOpinion
    # What a chat's second opinion sends, built by the server from the
    # chat's messages (never from what the model writes): the reply
    # reviewed, the user message it answers, up to EARLIER active text
    # messages before that one (the oldest dropped first), and the focus.
    # Only the messages' text is taken: not the system prompt, tool results,
    # thinking, work screen observations, Library passages or files.
    #
    # CHARS is the most it sends: earlier messages are dropped first, then
    # the reply and the question are cut, each with CUT at its end.
    #
    # An exchange where the reply, its question or a message kept before
    # them carries images or attached files is refused (Refused): no second
    # opinion is offered for it.
    #
    # The same build gives the summary the user is shown and its digest: an
    # offer is accepted, and run, only while a build gives the digest it was
    # shown with.
    module Payload
      EARLIER = 6
      CHARS = 20_000
      FOCUS_CHARS = 300
      CUT = "\n[... cut]"
      ROLES = %w[user assistant].freeze
      # Keys a message carries images or files in.
      FILE_KEYS = %w[images image attachments workbench_pictures artifacts].freeze

      Built = Struct.new(:query, :response, :earlier, :focus, :summary, :digest, keyword_init: true)

      class Refused < StandardError; end

      module_function

      # What is sent for the reply mid of messages, with focus.
      def build(messages, mid:, focus: nil)
        list = Array(messages).select { |m| m.is_a?(Hash) }
        reply_index = list.index { |m| m['mid'].to_s == mid.to_s && m['role'] == 'assistant' }
        raise Refused, 'the reply is not in this chat' unless reply_index

        reply = list[reply_index]
        question_index = (reply_index - 1).downto(0).find { |i| usable?(list[i], app_of(reply)) && list[i]['role'] == 'user' }
        raise Refused, 'the reply answers no message' unless question_index

        question = list[question_index]
        raise Refused, 'its text was removed' if [question, reply].any? { |m| Workspace::ErasedText.erased?(m) }

        earlier = earlier_of(list, question_index, app_of(reply))
        refuse_files!([reply, question, *earlier])

        fit(question['text'].to_s, reply['text'].to_s, earlier.map { |m| { 'role' => m['role'], 'text' => m['text'].to_s } },
            clean_focus(focus))
      end

      # Raises Refused when the user message of request_id (the message
      # being answered) or a message kept before it carries images or files:
      # checked before an offer is made.
      def check_turn!(messages, request_id:)
        list = Array(messages).select { |m| m.is_a?(Hash) }
        index = list.rindex { |m| m['role'] == 'user' && m['request_id'] == request_id }
        raise Refused, 'the message being answered is not in this chat' unless index

        refuse_files!([list[index], *earlier_of(list, index, app_of(list[index]))])
      end

      def clean_focus(focus)
        text = focus.to_s.strip[0, FOCUS_CHARS]
        text.nil? || text.empty? ? nil : text
      end

      def usable?(message, app_name)
        ROLES.include?(message['role']) && message['type'] != 'search' && message['active'] != false &&
          app_of(message) == app_name && !message['text'].to_s.strip.empty?
      end

      # The app whose chat a message is of: where the chat went on in another
      # one, that one.
      def app_of(message)
        message[ChatApp::CONTINUED] || message['app_name']
      end

      def earlier_of(list, index, app_name)
        list[0...index].select { |m| usable?(m, app_name) }.last(EARLIER)
      end

      def refuse_files!(messages)
        return unless messages.any? { |m| FILE_KEYS.any? { |key| files?(m[key]) } }

        raise Refused, 'images or attached files'
      end

      def files?(value)
        value.respond_to?(:empty?) ? !value.empty? : !value.nil?
      end

      def fit(query, response, earlier, focus)
        budget = CHARS - focus.to_s.length
        earlier = earlier.dup
        earlier.shift while !earlier.empty? && size(query, response, earlier) > budget
        trimmed = false
        if query.length + response.length > budget
          trimmed = true
          response = cut(response, budget - [query.length, budget / 4].min)
          query = cut(query, budget - response.length)
        end
        summary = { 'earlier' => earlier.size, 'characters' => size(query, response, earlier) + focus.to_s.length,
                    'cut' => trimmed }
        digest = Digest::SHA256.hexdigest(JSON.generate([query, response, earlier, focus]))
        Built.new(query: query, response: response, earlier: earlier, focus: focus, summary: summary, digest: digest)
      end

      def size(query, response, earlier)
        query.length + response.length + earlier.sum { |m| m['text'].length }
      end

      def cut(text, max)
        return text if text.length <= max

        text[0, [max - CUT.length, 0].max] + CUT
      end
    end
  end
end
