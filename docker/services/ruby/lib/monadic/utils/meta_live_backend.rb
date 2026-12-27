# frozen_string_literal: true

require 'json'
require 'http'
require_relative 'extra_logger'
require_relative 'model_spec'
require_relative '../adapters/vendors/meta_helper'

module Monadic
  # The model behind a voice conversation with Meta: what the voice model
  # hands over is asked of a chat model with this side's tools, as a chat
  # asks it (the same address, nothing kept: store: false).
  class MetaLiveBackend
    # The parts of the Meta helper that make a request and read its reply.
    class Api
      include MetaHelper

      def function(tool) = meta_function_tool(tool)
      def text(role, text) = meta_text_item(role, text)
      def replay(items) = items.filter_map { |item| meta_item_to_replay(item) }
      def answer(response) = meta_answer_of(response)
      def effort(model) = meta_effort_levels(model)&.fetch(:default)
    end

    # What came of a request: text, calls (function_call items), items (to
    # go back with the results), and error (a word for the log).
    Reply = Struct.new(:text, :calls, :items, :error, keyword_init: true)

    # Seconds to connect, to send and to wait for the whole reply.
    TIMEOUT = { connect: 20, write: 60, read: 180 }.freeze
    ASKED = "Do now what the user last asked for, with the tools it needs, and return the facts as plain text."

    def initialize(model:, instructions:, tools:, api_key:, web_search: false)
      @model = model
      @instructions = instructions
      @tools = tools
      @api_key = api_key
      @web_search = web_search
      @api = Api.new
    end

    def inspect = "#<#{self.class}>"

    # The conversation so far ([role, text]) as the first input of a work.
    def input_of(said)
      said.map { |role, text| @api.text(role, text) } << @api.text("system", ASKED)
    end

    # The body of a request. last: no tool may be called any more.
    def body(input, last: false)
      tools = @tools.map { |tool| @api.function(tool) }
      tools << MetaHelper::WEB_SEARCH_TOOL.dup if @web_search
      body = { "model" => @model, "store" => false, "stream" => false,
               "input" => [@api.text("system", @instructions), *input],
               "tools" => tools, "parallel_tool_calls" => false }
      body["tool_choice"] = "none" if last
      effort = @api.effort(@model)
      body.merge!("include" => [MetaHelper::ENCRYPTED_REASONING], "reasoning" => { "effort" => effort }) if effort
      body
    end

    # Asks once. Nothing is asked of a model that is not offered.
    def ask(input, last: false)
      return Reply.new(error: "model") unless MetaHelper.offered_model?(@model)

      res = HTTP.auth("Bearer #{@api_key}").timeout(**TIMEOUT)
                .post("#{MetaHelper::API_ENDPOINT}/responses", json: body(input, last: last))
      return Reply.new(error: "status #{res.status.to_i}") unless res.status.success?

      answer = @api.answer(JSON.parse(res.body.to_s))
      return Reply.new(error: "reply") if answer.error

      Reply.new(text: answer.text, calls: answer.calls, items: @api.replay(answer.items))
    rescue StandardError => e
      Reply.new(error: e.class.to_s)
    end
  end
end
