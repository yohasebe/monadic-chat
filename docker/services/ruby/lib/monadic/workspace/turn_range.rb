# frozen_string_literal: true

require 'digest'
require 'json'
require_relative '../workbench/terminal'
require_relative '../workbench/draw'

module Monadic
  module Workspace
    # The cards a deletion can cover, in the order shown in this app.
    module TurnRange
      module_function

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
        unless selected["role"] == "system"
          cards = shown.reject { |m| m["role"] == "system" }
          groups = turns(cards)
          turn = groups.find { |group| group.include?(selected) }
          if turn != groups.last && turn.any? { |m| installed?(m) }
            choices = { "below" => cards.drop_while { |m| m != turn.first } }
          else
            choices["turn"] = turn if turn.size > 1
            choices["below"] = cards.drop_while { |m| m != selected } unless selected == cards.last
          end
        end

        identity = shown.map do |m|
          [m["mid"], m["role"], m["request_id"], m["reply_to"], installed?(m), drawn?(m), m["text"]]
        end
        key = [session[:chat_id], session[:_ws_generation], app, mid, identity]
        { plan: Digest::SHA256.hexdigest(JSON.generate(key)), selected: selected, choices: choices }
      end

      def drawn?(card)
        Array(card[Workbench::Draw::KEY]).any?
      end

      def options(plan)
        plan[:choices].map do |scope, cards|
          { scope: scope, from: cards.first["mid"], count: cards.size,
            installed: cards.any? { |m| installed?(m) }, drawn: cards.any? { |m| drawn?(m) } }
        end
      end
    end
  end
end
