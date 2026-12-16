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

      def turns(cards)
        cards.each_with_object([]) do |card, groups|
          first = groups.last&.first
          request = first && first["request_id"]
          reply = card["reply_to"]
          if card["role"] == "assistant" && first && first["role"] == "user" &&
             (!reply || !request || reply == request)
            groups.last << card
          else
            groups << [card]
          end
        end
      end

      def installed?(card)
        card["role"] == "assistant" && card[Workbench::Terminal::INSTALLED] == true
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
