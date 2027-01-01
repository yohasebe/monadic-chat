# frozen_string_literal: true

require "async"
require "async/queue"
require "async/http/endpoint"
require "async/websocket/client"
require "json"
require_relative "extra_logger"
require_relative "gemini_transcription"
require_relative "realtime_stt_wire"

module Monadic
  module Utils
    # One recording transcribed while it is made. The page's audio and
    # commands, the provider's messages and the end of a connection all go
    # through one inbox and are handled one after another, so none of them
    # can overtake another.
    #
    # A recording can take several connections: a provider limits the length
    # of one, and one can be closed midway. The text of the earlier ones is
    # kept, and one result is given, when the recording is stopped:
    #   tell.(:partial, text)
    #   tell.(:final, text, incomplete)  incomplete: some audio may be missing
    #   tell.(:error, message)
    class RealtimeSttRecording
      READY_LIMIT = 15
      ANSWER_LIMIT = 15
      # The end of the audio may be reported before its last text arrives:
      # the result waits for this long without text, and for this long at
      # most while none came or a guess has no finished text.
      SETTLE = 0.5
      SETTLE_LIMIT = 2
      WRITE_LIMIT = 5
      # A chunk of 16-bit samples with a root mean square over this (about
      # -50 dBFS) can hold speech.
      QUIET = 100
      # No audio for this long: the page is gone.
      IDLE_LIMIT = 30

      Connection = Struct.new(:socket, :task, :transcript, :ready, :started_at, :ended_at, :turn_end_at, :text_at, :sound, :deadline)

      def initialize(model:, lang:, slots:, id: "", &tell)
        @id = id
        @model = model
        @lang = lang
        @slots = slots
        @tell = tell
        @wire = RealtimeSttWire.for(model)
        @inbox = Async::Queue.new
        @pending = []
        @kept = ""
      end

      # Whether audio of the recording `id` belongs here, even when it is over:
      # a chunk can still be on its way when a recording ends.
      def takes?(id)
        id == @id && !(id.empty? && @over)
      end

      def over?
        !!@over
      end

      def stopped?
        !!@stopped
      end

      def append(chunk)
        return if @held || @over || @stopped

        @heard_at = now
        @task ||= start
        @inbox.enqueue([:audio, chunk]) if @task
      end

      def stop
        return if @stopped || @over

        @stopped = true
        @held ? give(*@held) : @inbox.enqueue([:stop])
      end

      def abort
        @over = true
        @connection&.task&.stop
        @inbox.enqueue([:abort])
      end

      def wait
        @task&.wait
      end

      private

      def now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def log(text)
        ExtraLogger.log { "[AudioStream] #{text}" }
      end

      def start
        @api_key = CONFIG[@wire::API_KEY].to_s.strip
        if @api_key.empty?
          fail_with("#{@wire::API_KEY} is not configured")
          return
        end
        ExtraLogger.log { "[STT] route=realtime provider=#{ModelSpec.stt_provider(@model)} model=#{@model} language=#{@lang || 'auto'}" }
        Async { run }
      end

      def run
        connect
        until @over || @held
          due = [@connection.deadline, (@heard_at + IDLE_LIMIT unless @stopped)].compact.min
          item = @inbox.dequeue(timeout: due && [due - now, 0.001].max)
          take(*item) if item
          time_up unless @over || @held
        end
      rescue StandardError => e
        log("failed: #{e.class}: #{e.message}")
        fail_with("Realtime STT failed: #{e.message}")
      ensure
        disconnect
      end

      def connect
        connection = Connection.new(transcript: RealtimeSttWire.new_transcript, deadline: now + READY_LIMIT)
        @connection = connection
        @connection.task = Async { read(connection) }
      end

      def disconnect
        @connection&.task&.stop
      end

      def read(connection)
        endpoint = Async::HTTP::Endpoint.parse(@wire::URL, alpn_protocols: ["http/1.1"])
        @slots.acquire do
          Async::WebSocket::Client.connect(endpoint, headers: @wire.headers(@api_key)) do |socket|
            connection.socket = socket
            write(@wire.setup(@model, @lang))
            while (message = socket.read)
              payload = parse(message)
              @inbox.enqueue([:message, connection, payload]) if payload
            end
          end
        end
        @inbox.enqueue([:closed, connection, nil])
      rescue StandardError => e
        @inbox.enqueue([:closed, connection, e.message])
      end

      def parse(message)
        payload = JSON.parse(message.respond_to?(:buffer) ? message.buffer : message.to_s)
        payload if payload.is_a?(Hash)
      rescue JSON::ParserError
        nil
      end

      def take(kind, *rest)
        case kind
        when :audio
          @pending << rest.first
          go_on
        when :stop
          @stopping = true
          go_on
        when :message
          connection, payload = rest
          @wire.events(connection.transcript, payload).each do |event, text|
            hear(event, text) if connection.equal?(@connection) && !@over && !@held
          end
        when :closed
          lost(rest.last) if rest.first.equal?(@connection)
        end
      end

      def hear(event, text)
        log("event=#{event}#{" len=#{text.length}" if text}")
        case event
        when :ready
          return if @connection.ready

          @connection.ready = true
          @connection.deadline = nil
          go_on
        when :partial
          @connection.text_at = now
          @connection.deadline = @connection.ended_at + ANSWER_LIMIT if @connection.ended_at
          @tell.call(:partial, joined(text))
          settle
        when :final
          @connection.ended_at ? conclude(text) : @tell.call(:final, joined(text), false)
        when :turn_end
          return unless @connection.ended_at

          @connection.turn_end_at ||= now
          settle
        when :error then fail_with("Realtime STT: #{text}")
        end
      end

      # Sends what is waiting, and the end of the audio when it is due.
      def go_on
        connection = @connection
        return if !connection.ready || connection.ended_at

        full = @wire::SESSION_SECONDS && connection.started_at && now - connection.started_at >= @wire::SESSION_SECONDS
        send_audio unless full
        end_audio if full || @stopping
      rescue StandardError => e
        lost(e.message) unless @over
      end

      def send_audio
        return if @pending.empty?

        unless @connection.started_at
          opening = @wire.start
          write(opening) if opening
          @connection.started_at = now
        end
        until @over || @pending.empty?
          @connection.sound ||= sound?(@pending.first)
          write(@wire.append(@pending.first))
          @pending.shift
        end
      end

      def end_audio
        return conclude("") unless @connection.started_at

        write(@wire.finish)
        @connection.ended_at = now
        @connection.deadline = now + (silent? ? @wire::SILENCE_LIMIT : ANSWER_LIMIT)
      end

      # Nothing that could be speech was sent, and nothing was heard, where
      # the provider does not answer silence.
      def silent?
        @wire::SILENCE_LIMIT && !@connection.sound && !@connection.text_at
      end

      def sound?(chunk)
        samples = chunk.unpack1("m").unpack("s<*")
        samples.any? && samples.sum { |sample| sample * sample } > samples.size * QUIET * QUIET
      end

      def write(frame)
        Async::Task.current.with_timeout(WRITE_LIMIT) do
          @connection.socket.write(frame.to_json)
          @connection.socket.flush
        end
      end

      def settle
        connection = @connection
        return unless connection.turn_end_at

        complete = connection.text_at && @wire.settled?(connection.transcript)
        due = complete ? [connection.turn_end_at, connection.text_at].max + SETTLE : connection.turn_end_at + SETTLE_LIMIT
        connection.deadline = [due, connection.ended_at + ANSWER_LIMIT].min
      end

      def time_up
        return @over = true if !@stopped && now - @heard_at >= IDLE_LIMIT

        connection = @connection
        return unless connection.deadline && now >= connection.deadline
        return lost("no answer to the session setup") unless connection.ready

        text = heard
        return conclude(text) if connection.turn_end_at || (connection.ended_at && silent?)
        return fail_with("Realtime STT timed out waiting for transcript") if @stopping && @pending.empty? && text.empty?

        @incomplete = true
        conclude(text)
      end

      def heard
        @wire.text_of(@connection.transcript)
      end

      def joined(text)
        GeminiTranscription.join(@kept, text)
      end

      # The connection has given its text.
      def conclude(text)
        @kept = joined(text)
        disconnect
        @stopping && @pending.empty? ? give(:final, @kept) : connect
      end

      # The connection was closed or cannot be used. Another one follows only
      # after one that heard something.
      def lost(reason)
        log("connection ended: #{reason || 'closed'}")
        text = heard
        return conclude(text) if @connection.turn_end_at

        @incomplete = true
        return conclude(text) unless text.empty?

        fail_with("Realtime STT: the connection was closed#{": #{reason}" unless reason.to_s.empty?}")
      end

      # No more of the recording is sent. What was heard is its result, when
      # it is stopped; without any, the reason is told now and again then.
      def fail_with(message)
        return if @over

        text = @connection ? joined(heard) : ""
        kind, text = text.empty? ? [:error, message] : [:final, text]
        @incomplete = true
        return give(kind, text) if @stopped

        @held = [kind, text]
        @tell.call(:error, message) if kind == :error
      end

      def give(kind, text)
        return if @over

        @over = true
        kind == :final ? @tell.call(:final, text, !!@incomplete) : @tell.call(kind, text)
      end
    end
  end
end
