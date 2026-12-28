# frozen_string_literal: true

require 'digest'
require 'json'
require 'time'
require_relative '../workbench/terminal'
require_relative '../workbench/draw'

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

      def visible(messages, app)
        return [] if app.to_s.empty?

        messages.select { |m| m["type"] != "search" && m["app_name"] == app }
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

        cards = visible(session[:messages] || [], message["app_name"] || app_of(session))
        cards << message if pending
        each_number(cards) { |card, number| return number if card["mid"] == message["mid"] }
        nil
      end

      def html(session, message, pending: false)
        { "type" => "html", "content" => Workbench::Terminal.without_runs(message),
          "turn_number" => number_for(session, message, pending: pending) }.compact
      end

      def history(cards)
        # Older imports can lack message IDs. Keep the page order, including system slots.
        positions = Array.new(cards.size)
        each_number(cards) { |_, number, index| positions[index] = number }
        { "type" => "past_messages", "content" => Workbench::Terminal.page(cards), "turn_numbers" => positions }
      end

      def installed?(card)
        Workbench::Terminal.installed?(card)
      end

      def app_of(session)
        (session[:parameters] || session["parameters"] || {})["app_name"]
      end

      def plan(session, mid)
        all = session[:messages] || []
        app = app_of(session)
        shown = visible(all, app)
        counts = all.map { |m| m["mid"] }.tally
        return unless shown.all? { |m| (id = m["mid"]).is_a?(String) && !id.strip.empty? && counts[id] == 1 }

        selected = shown.find { |m| m["mid"] == mid }
        return unless selected

        choices = { "message" => [selected] }
        restricted = false
        turn = nil
        unless selected["role"] == "system"
          groups = turns(shown)
          turn = groups.find { |group| group.include?(selected) }
          restricted = turn != groups.last && turn.any? { |m| installed?(m) }
          choices = {} if restricted
          choices["turn"] = turn if turn.size > 1 && !restricted
          # To the end of the chat, with the system messages added on the way.
          below = shown.drop_while { |m| m != turn.first }
          choices["below"] = below unless below == turn
        end

        identity = shown.map do |m|
          [m["mid"], m["role"], m["request_id"], m["reply_to"], installed?(m), drawn?(m), m["text"]]
        end
        ranges = choices.transform_values { |range| range.map { |m| m["mid"] } }
        key = [session[:chat_id], session[:_ws_generation], app, mid, identity, ranges]
        { plan: Digest::SHA256.hexdigest(JSON.generate(key)), selected: selected, choices: choices,
          restricted: restricted, editable: !restricted || selected["role"] != "assistant",
          prompt: prompt_of(turn), last: shown.last }
      end

      # The user's message a turn began with, when it has words to put back
      # into the input.
      def prompt_of(turn)
        first = turn&.first
        first if first && first["role"] == "user" && !first["text"].to_s.strip.empty?
      end

      # A message that failed to send can be taken back by itself only while
      # it ends the chat as it was sent: no reply, not stopped, not edited.
      def withdrawable?(plan, request_id)
        card = plan[:selected]
        card["role"] == "user" && card == plan[:last] && plan[:choices].key?("message") &&
          !card["reply_stopped"] && !card[EDITED_AT] &&
          request_id.is_a?(String) && card["request_id"] == request_id
      end

      def drawn?(card)
        Array(card[Workbench::Draw::KEY]).any?
      end

      def options(plan)
        plan[:choices].map do |scope, cards|
          option = { scope: scope, from: cards.first["mid"], count: cards.size,
                     installed: cards.any? { |m| installed?(m) }, drawn: cards.any? { |m| drawn?(m) },
                     own: cards.filter_map { |m| m["mid"] if m["role"] == "user" } }
          # Only a range from a turn's start to the end of the chat gives
          # its first message back.
          prompt = plan[:prompt]
          option[:prompt] = prompt["mid"] if prompt && cards.first == prompt && cards.last == plan[:last]
          option
        end
      end
    end
  end
end
