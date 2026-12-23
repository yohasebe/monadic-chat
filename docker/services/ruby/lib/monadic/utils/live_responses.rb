# frozen_string_literal: true

require "http"
require_relative "extra_logger"

module Monadic
  # The responses the backend of a live conversation made. The provider
  # keeps them though the conversation itself is not kept, so they are
  # deleted once the conversation is over.
  module LiveResponses
    URL = "https://api.openai.com/v1/responses/"
    ID = /\A[A-Za-z0-9_-]{1,128}\z/
    # Seconds one request may take, seconds before each further try of what
    # is not known to be gone, and seconds for all.
    REQUEST = 10
    AGAIN = [5, 60].freeze
    ALL = 180

    module_function

    # Deletes the responses (id => whether it was seen to end) in a thread
    # of its own, which is returned (nil where there is none to delete).
    # One that is not there is gone if it had ended; one still being made
    # may be kept later, so it is asked for again. An id of a form that is
    # no part of an address is not asked for. The log has their numbers alone.
    def forget(responses, api_key:, tag: nil, again: AGAIN)
      return nil if responses.empty? || api_key.to_s.empty?

      left = responses.dup
      Thread.new do
        till = Process.clock_gettime(Process::CLOCK_MONOTONIC) + ALL
        found = {}
        [0, *again].each do |wait|
          sleep(wait)
          left.each { |id, over| found[id] = outcome(id, over, api_key, till) || found[id] }
          left = left.reject { |id, _| found[id] == :gone }
          break if left.empty?
        end
        counts = left.keys.map { |id| found[id] || :left }.tally
        Monadic::Utils::ExtraLogger.log do
          "[Live session=#{tag}] backend responses deleted=#{responses.size - left.size} " \
            "not deleted=#{counts[:left].to_i} not known=#{counts[:unknown].to_i}"
        end
      rescue StandardError => e
        Monadic::Utils::ExtraLogger.log { "[Live session=#{tag}] backend responses not deleted: #{e.class}" }
      end
    end

    # What came of asking for a response to be deleted: :gone, :unknown (it
    # is not there, and was not seen to end) or :left. nil where it was not
    # asked for because the time for all is over.
    def outcome(id, over, api_key, till)
      return :left unless id.to_s.match?(ID)
      return nil if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= till

      status = HTTP.auth("Bearer #{api_key}").timeout(REQUEST).delete("#{URL}#{id}").status.to_i
      return :gone if (200..299).cover?(status)

      status == 404 ? (over ? :gone : :unknown) : :left
    rescue StandardError
      :left
    end
  end
end
