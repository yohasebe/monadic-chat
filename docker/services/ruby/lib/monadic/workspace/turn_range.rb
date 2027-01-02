# frozen_string_literal: true

require 'digest'
require 'json'
require 'time'
require_relative '../workbench/terminal'
require_relative '../workbench/draw'
require_relative 'erased_text'
require_relative '../common_ground'

module Monadic
  module Workspace
    # The cards a deletion can cover, in the order shown in this app.
    module TurnRange
      # When the user last changed a message's text (ISO 8601).
      EDITED_AT = "edited_at"

      module_function

      def edited_at(value)
        Time.iso8601(value).utc.iso8601 if value.is_a?(String)
      rescue ArgumentError
        nil
      end

      # The messages of app's chat; also those of an app that is gone, whose
      # chat goes on in this one.
      def visible(messages, app)
        return [] if app.to_s.empty?

        messages.select { |m| m["type"] != "search" && of_app?(m, app) }
      end

      # The messages of the session's chat: all of one that is only shown.
      def of(session, app = app_of(session))
        return visible(session[:messages] || [], app) if Monadic::ChatOrigin.goes_on?(session)

        session[:messages].reject { |m| m["type"] == "search" }
      end

      def of_app?(message, app)
        message["app_name"] == app || (!app.nil? && message[Monadic::ChatApp::CONTINUED] == app)
      end

      # The deletion groups and the page badges use the same first card.
      def each_number(cards)
        first = nil
        number = 0
        cards.each_with_index do |card, index|
          next if card["role"] == "system"

          request = first && first["request_id"]
          reply = card["reply_to"]
          joins = card["role"] == "assistant" && first && first["role"] == "user" &&
                  (!reply || !request || reply == request)
          unless joins
            first = card
            number += 1
          end
          yield card, number, index
        end
      end

      def turns(cards)
        groups = []
        each_number(cards) { |card, number| (groups[number - 1] ||= []) << card }
        groups
      end

      def numbers(cards)
        result = {}
        each_number(cards) { |card, number| result[card["mid"]] = number if card["mid"] }
        result
      end

      # Numbers travel on the envelope only. HTML can be sent before the
      # reply is appended, while a provider's user card is already recorded.
      def number_for(session, message, pending: false)
        return unless message.is_a?(Hash) && message["mid"]

        cards = of(session, message["app_name"] || app_of(session))
        cards << message if pending
        each_number(cards) { |card, number| return number if card["mid"] == message["mid"] }
        nil
      end

      # The messages as the page is given them.
      def page(messages)
        Workbench::Terminal.page(messages).map { |message| CommonGround.without(message) }
      end

      def html(session, message, pending: false)
        { "type" => "html", "content" => page([message]).first,
          "turn_number" => number_for(session, message, pending: pending) }.compact
      end

      def history(cards)
        # Older imports can lack message IDs. Keep the page order, including system slots.
        positions = Array.new(cards.size)
        each_number(cards) { |_, number, index| positions[index] = number }
        { "type" => "past_messages", "content" => page(cards), "turn_numbers" => positions }
      end

      def installed?(card)
        Workbench::Terminal.installed?(card)
      end

      def app_of(session)
        (session[:parameters] || session["parameters"] || {})["app_name"]
      end

      # What can be done from the message mid: the texts that can be removed
      # (erase: of the message, or of its turn) and the cards that can be
      # deleted (delete: always to the end of the chat, so that what is left
      # is how the chat once stood).
      def plan(session, mid)
        all = session[:messages] || []
        app = app_of(session)
        shown = of(session, app)
        counts = all.map { |m| m["mid"] }.tally
        return unless shown.all? { |m| (id = m["mid"]).is_a?(String) && !id.strip.empty? && counts[id] == 1 }

        selected = shown.find { |m| m["mid"] == mid }
        return unless selected

        groups = turns(shown)
        turn = groups.find { |group| group.include?(selected) }
        # The app's own prompt begins the messages and is no card.
        fixed = selected["role"] == "system" && selected.equal?(all.first)
        choices = { "erase" => fixed ? {} : erasable(selected, turn), "delete" => fixed ? {} : deletable(shown, selected, turn) }
        restricted = turn && turn != groups.last && turn.any? { |m| installed?(m) } || false

        identity = shown.map do |m|
          [m["mid"], m["role"], m["request_id"], m["reply_to"], installed?(m), drawn?(m), ErasedText.erased?(m), m["text"],
           m[CommonGround::KEY]]
        end
        ranges = choices.transform_values { |scopes| scopes.transform_values { |range| range.map { |m| m["mid"] } } }
        key = [session[:chat_id], session[:_ws_generation], app, mid, identity, ranges]
        partly = turn.to_a.any? { |m| ErasedText.erased?(m) }
        { plan: Digest::SHA256.hexdigest(JSON.generate(key)), selected: selected, choices: choices, restricted: restricted, partly: partly,
          editable: !ErasedText.erased?(selected) && (!restricted || selected["role"] != "assistant"),
          prompt: prompt_of(turn), last: shown.last, messages: all }
      end

      def erasable(selected, turn)
        one = [selected].reject { |m| ErasedText.erased?(m) }
        whole = (turn || []).reject { |m| ErasedText.erased?(m) }
        { "message" => one, "turn" => (whole unless whole == one) }.reject { |_, cards| cards.nil? || cards.empty? }
      end

      # The turn, when it ends the chat ("message" when it is one card), or
      # everything from its start, with the system messages added on the way.
      # A system message has no turn: it is deleted by itself at the end.
      def deletable(shown, selected, turn)
        below = shown.drop_while { |m| m != (turn ? turn.first : selected) }
        return { "message" => below } if below == [selected]
        return {} unless turn

        { below == turn ? "turn" : "below" => below }
      end

      # The user's message a turn began with, when it has words to put back
      # into the input.
      def prompt_of(turn)
        first = turn&.first
        first if first && first["role"] == "user" && !ErasedText.erased?(first) && !first["text"].to_s.strip.empty?
      end

      # A message that failed to send can be taken back by itself only while
      # it ends the chat as it was sent: no reply, not stopped, not edited.
      def withdrawable?(plan, request_id)
        card = plan[:selected]
        card["role"] == "user" && card == plan[:last] && plan[:choices]["delete"].key?("message") &&
          !card["reply_stopped"] && !card[EDITED_AT] && !ErasedText.erased?(card) &&
          request_id.is_a?(String) && card["request_id"] == request_id
      end

      def drawn?(card)
        Array(card[Workbench::Draw::KEY]).any?
      end

      def options(plan)
        erase = plan[:choices]["erase"].map do |scope, cards|
          option = { action: "erase", scope: scope, from: cards.first["mid"], installed: cards.any? { |m| installed?(m) },
                     mids: cards.map { |m| m["mid"] } }
          # Another text of the turn was removed before.
          option[:rest] = true if scope == "turn" && plan[:partly]
          option
        end
        erase + plan[:choices]["delete"].map do |scope, cards|
          option = { action: "delete", scope: scope, from: cards.first["mid"], count: cards.size,
                     installed: cards.any? { |m| installed?(m) }, drawn: cards.any? { |m| drawn?(m) },
                     own: cards.filter_map { |m| m["mid"] if m["role"] == "user" && !ErasedText.erased?(m) } }
          revived = CommonGround.revived(plan[:messages], plan[:messages] - cards)
          option[:revived] = revived unless revived.empty?
          prompt = plan[:prompt]
          option[:prompt] = prompt["mid"] if prompt && cards.first == prompt
          option
        end
      end
    end
  end
end
