# frozen_string_literal: true

require 'async'
require 'async/queue'
require 'async/condition'
require 'async/semaphore'
require 'async/http/endpoint'
require 'async/websocket/client'
require 'json'
require 'openssl'
require 'securerandom'
require 'socket'
require_relative 'extra_logger'
require_relative 'live_transcript'

module Monadic
  # One voice conversation with a provider whose session has no turns: both
  # sides speak when they will, audio goes each way all the time, and what
  # was said comes as fragments of transcript.
  #
  # The bridge knows nothing of the page's session. It is given three
  # things to call: page (a message for the page), said (what one of the
  # two said, settled), and ended (the conversation is over, once). It goes
  # on to its end by itself: closing it asks, and the task of the bridge
  # says goodbye to the provider and gives its place back.
  #
  # Only what is listed here is sent to the provider: the start (with what
  # was said before in the chat, history:), audio once the provider said it
  # started, a fixed answer to a request to delegate or, where the
  # conversation has tools, the results of the calls its backend made (and
  # an image a result came with), and the close.
  #
  # With tools (backend:), the provider gives the model's requests to a
  # model of its own, which calls the tools named at the start; run: is
  # given each call and a place to put its result, from any thread.
  class LiveBridge
    URL = "wss://api.openai.com/v1/live/sessions"
    VOICE = "marin"
    RATE = 24_000
    # Seconds for the connection and the provider's word that it started.
    START_WAIT = 15
    # Seconds the provider's word that it closed is waited for.
    CLOSE_WAIT = 5
    # The same when the server itself is stopping: under the second the
    # server has to stop in.
    EXIT_WAIT = 0.5
    # Seconds with nothing said by either that end the conversation.
    IDLE_LIMIT = 120
    # Seconds a conversation lasts at most.
    TOTAL_LIMIT = 1800
    # Seconds between looks at the clocks and at what was said.
    TICK = 0.25
    # Seconds without audio from the provider that end a stretch of its
    # speech, as the page's player is told.
    SPEECH_GAP = 0.6
    # Tokens of instructions the provider takes.
    INSTRUCTION_TOKENS = 16_384
    # Requests to delegate that are answered in any one minute.
    DELEGATION_REPLIES = 10
    # Errors of the provider after which the conversation ends.
    ERRORS = 5
    # Chunks of audio that wait to be sent; more are dropped.
    BACKLOG = 50
    # Messages that wait for the page to take them; more are dropped.
    PAGE_BACKLOG = 200
    # The least a sample of the provider's audio is, of 32,768, for the
    # chunk it is in to be sound and not silence.
    SOUND = 64
    # The chunks of silence kept from before a stretch of speech and given
    # to the page with it: the audio comes no faster than it is heard, and
    # these are what the page's player has in hand when one comes late.
    LEAD = 2
    NO_TOOLS = "Tools are not available in this conversation. Say so to the user in a few words."
    # The provider lets the model ask for work whether or not there are
    # tools: the instructions say there are none.
    WITHOUT_TOOLS = "Delegation policy: There are no backend tools in this conversation. Never delegate. " \
                    "Answer from what you know; if a request needs a tool, say briefly that you cannot do it here."
    # Said in place of it where the conversation has tools: their names.
    WITH_TOOLS = "Delegation policy: Delegate when a request needs one of the backend's tools, and only then. " \
                 "The backend's tools: %s."
    # Calls of tools that are run in any one minute of a conversation.
    TOOL_RUNS = 20
    # Characters of a call's arguments, and of a result.
    ARGUMENTS = 20_000
    OUTPUT = 20_000
    # What says that a response of the backend's ended.
    OVER = %w[response.completed response.failed response.incomplete].freeze
    # Characters of an image a result comes with, as a data URL.
    IMAGE = 20_000_000
    PICTURE = %r{\Adata:image/[a-z0-9.+-]+;base64,}
    # What the provider takes of what was said before: messages, and tokens
    # of them all.
    INPUT_MESSAGES = 128
    INPUT_TOKENS = 8_192
    TOO_MANY = "❌ Not run: too many tool calls in this conversation for now. Answer with what you have."
    NOT_A_CALL = "❌ Not run: the call's arguments are not a JSON object of a size that is taken."
    NOT_RUN = "❌ The tool could not be run."
    WORD = %r{\A[A-Za-z0-9_.:/-]{1,64}\z}
    ID = /\A[A-Za-z0-9_.:-]{1,128}\z/

    class << self
      # The first message of a session: these fields and no other.
      # greeting: what the model is asked to open the conversation with.
      # backend: the model, instructions and tools of the conversation's
      # backend, where it has tools. history: what was said before
      # (input_of), which the greeting comes after.
      def start_event(model:, instructions:, greeting: nil, backend: nil, history: [])
        session = {
          "model" => model,
          "audio" => { "format" => { "type" => "audio/pcm", "rate" => RATE }, "output" => { "voice" => VOICE } },
          "store" => false,
          "delegation" => delegation_of(backend)
        }
        text = instructions.to_s.strip
        session["instructions"] = text unless text.empty?
        input = history.to_a + (greeting.to_s.strip.empty? ? [] : [asked(greeting)])
        session["input"] = input unless input.empty?
        { "type" => "session.start", "event_id" => "evt_#{SecureRandom.hex(12)}", "session" => session }
      end

      # Who answers the model's requests: this side with a fixed text, or
      # the provider's backend with the tools given, one call at a time.
      def delegation_of(backend)
        return { "type" => "client" } unless backend

        { "type" => "responses",
          "responses" => { "model" => backend[:model], "instructions" => backend[:instructions],
                           "tools" => backend[:tools], "tool_choice" => "auto", "parallel_tool_calls" => false } }
      end

      # About how many tokens text is. An estimate that errs to more.
      def tokens_about(text)
        text = text.to_s
        plain = text.count("\u0000-\u007f")
        (plain / 3.0).ceil + ((text.length - plain) * 1.5).ceil
      end

      def asked(text)
        { "type" => "message", "role" => "developer",
          "content" => [{ "type" => "input_text", "text" => text.to_s.strip }] }
      end

      # What was said before ([role, text], the oldest first) as the
      # provider takes it: the latest that fit, in their order, with room
      # left for the greeting. One that does not fit ends it: none is cut.
      def input_of(said, greeting: nil)
        asked = greeting.to_s.strip.empty? ? nil : greeting
        room = INPUT_MESSAGES - (asked ? 1 : 0)
        tokens = INPUT_TOKENS - (asked ? tokens_about(asked) : 0)
        kept = []
        said.reverse_each do |role, text|
          tokens -= tokens_about(text)
          break if kept.size >= room || tokens.negative?

          kept.unshift({ "type" => "message", "role" => role,
                         "content" => [{ "type" => role == "user" ? "input_text" : "output_text", "text" => text }] })
        end
        kept
      end

      def too_long?(instructions)
        tokens_about(instructions) > INSTRUCTION_TOKENS
      end
    end

    attr_reader :reason, :seconds

    def initialize(model:, instructions:, api_key:, slot:, page:, said:, ended:, greeting: nil, tag: nil,
                   outline: nil, clock: nil, limits: {}, backend: nil, run: nil, history: [], forget: nil)
      @model = model
      @instructions = instructions
      @greeting = greeting
      @api_key = api_key
      @slot = slot
      @page = page
      @said = said
      @ended = ended
      @tag = tag
      @outline = outline || ->(value) { value.is_a?(Hash) ? value.keys : value.class }
      @clock = clock || -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
      @limits = { start: START_WAIT, close: CLOSE_WAIT, exit: EXIT_WAIT, idle: IDLE_LIMIT, total: TOTAL_LIMIT,
                  tick: TICK, speech_gap: SPEECH_GAP }.merge(limits)
      @history = history
      @backend = backend if backend && run
      @forget = forget
      @made = {}
      @run = run
      @results = Thread::Queue.new
      @works = {}
      @runs = []
      @out = Async::Queue.new
      @told = Async::Queue.new
      @untold = 0
      @silent = 0
      @still = 0.0
      @closed = Async::Condition.new
      @giving = Async::Semaphore.new(1)
      @transcript = LiveTranscript.new
      @answered = {}
      @errors = 0
      @dropped = 0
      @seconds = nil
    end

    # The key and the instructions are in no text made of the bridge.
    def inspect
      "#<#{self.class} #{@tag}>"
    end

    # Begins the bridge in a task of its own, which what began it does not
    # take down with itself.
    def start
      @task = Async::Task.new(Async::Task.current.reactor) { run }
      @task.run
      self
    end

    def open?
      @open == true && !@closing
    end

    def closing?
      @closing == true
    end

    def finished?
      @finished == true
    end

    # Audio of the microphone, base64 of 16-bit samples. Sent only while the
    # conversation is open; none is kept for later.
    def audio(content)
      return unless open?
      return @dropped += 1 unless content.is_a?(String) && @out.size < BACKLOG && samples?(content)

      @out.enqueue(audio_event(content))
    end

    # Asks the conversation to end. settle: what was said and is not yet
    # given is given first. The first reason stays.
    # The closing is asked for before anything is given to the page, which
    # may not take it. What is left is given in a task of its own, which the
    # end waits for (given); apart: the caller does not wait for it.
    def close(reason, settle: false, apart: false)
      return if @closing

      left = settle && @open ? @transcript.finish : []
      @reason = reason
      @closing = true
      @closing_at = @clock.call
      @out.enqueue(:close)
      return if left.empty?

      @last = Async { give(left) }
      @last.wait unless apart
    end

    # A look at the clocks. Nothing is sent to the page from here, so a page
    # that takes nothing holds no limit back.
    def tick(now = @clock.call)
      return cut(now) if @closing

      if @open
        return close(:time_limit, settle: true, apart: true) if now - @started_at >= @limits[:total]

        close(:idle, settle: true, apart: true) if now - @heard_at >= @limits[:idle]
      elsif @opened_at && now - @opened_at >= @limits[:start]
        close(:start_timeout)
      end
    end

    # What the page is given as time goes: the end of a stretch of speech,
    # and what was said and is settled by now.
    def show(now = @clock.call)
      return unless open?

      quiet(now)
      give(@transcript.take(now))
    end

    # The results that came are given to the backend.
    def answers
      result(*@results.pop(true)) until @results.empty?
    end

    # What the provider sent.
    def take(event)
      case event["type"]
      when "session.started" then started(event)
      when "session.input_transcript.delta" then heard(:user, event)
      when "session.output_transcript.delta" then heard(:assistant, event)
      when "session.output_audio.delta" then spoken(event)
      when "session.usage.updated" then used(event)
      when "session.delegation.created" then delegated(event)
      when "response.event" then responded(event)
      when "session.closed" then closed(event)
      when "error" then failed(event)
      else log { "event #{word(event['type'])} #{@outline.call(event.except('type'))}" }
      end
    end

    private

    def audio_event(content) = { "type" => "session.input_audio.append", "audio" => content }

    def run
      @slot.acquire do
        relay unless @closing
      end
    rescue StandardError => e
      log { "bridge error: #{e.class}" }
      @reason ||= :failed
    ensure
      finish
    end

    def relay
      @opened_at = @clock.call
      clocks = Async { watch { tick } }
      answerer = Async { watch { answers } }
      shower = Async { watch { show } }
      teller = Async { pass }
      conn = Async::Task.current.with_timeout(@limits[:start]) { connect }
      return if @closing

      write(conn, opening)
      @sent = true
      reader = Async { read(conn) }
      while (item = @out.dequeue)
        break if item.is_a?(Symbol)

        write(conn, item)
      end
      goodbye(conn, @limits[:close])
      given
    rescue Async::TimeoutError
      @reason ||= :start_timeout
    rescue StandardError => e
      # The connection was not made, or what was written did not go.
      log { "connection error: #{e.class}" }
      gone(@sent ? :connection_lost : :no_connection)
      given
    ensure
      # Stopped from outside (the server is going down): a short goodbye,
      # which another stop does not cut.
      unless @goodbye || !@sent || @gone
        @reason ||= :exit
        @closing = true
        reader&.stop
        Async::Task.current.defer_stop { goodbye(conn, @limits[:exit], inline: true) }
      end
      clocks&.stop
      answerer&.stop
      shower&.stop
      teller&.stop
      reader&.stop
      hang_up(conn)
    end

    # The first message of the connection.
    def opening
      self.class.start_event(model: @model, instructions: @instructions, greeting: @greeting, backend: @backend,
                             history: @history)
    end

    # A look every while, which goes on though one fails.
    def watch
      loop do
        sleep(@limits[:tick])
        yield
      rescue StandardError => e
        log { "tick failed: #{e.class}" }
      end
    end

    # A closing that takes too long (the provider reads nothing, so what is
    # written waits, and the close behind it): the task is stopped, which
    # ends that write, and the connection is ended underneath with no frame
    # written (hang_up). The closing's own wait comes first.
    def cut(now)
      return if @cut || @finished || now - (@closing_at ||= now) < @limits[:close] + @limits[:exit]

      @cut = true
      log { "closing took too long: the connection is cut" }
      gone(:connection_lost)
      @task&.stop
    end

    # The connection underneath is shut: what waits to be written to it
    # fails at once, the close of TLS too.
    def sever(conn)
      io = conn.framer.instance_variable_get(:@stream).to_io
      io = io.to_io if io.is_a?(OpenSSL::SSL::SSLSocket)
      io.shutdown(Socket::SHUT_RDWR)
    rescue StandardError => e
      log { "connection not cut: #{e.class}" }
    end

    # What is being given at the closing, and what was left to give, is
    # given, for a while, before the end is told.
    def given
      Async::Task.current.with_timeout(@limits[:exit]) do
        @last&.wait
        @giving.acquire { nil }
      end
    rescue StandardError
      nil
    end

    def connect
      endpoint = Async::HTTP::Endpoint.parse(URL, alpn_protocols: ["http/1.1"])
      Async::WebSocket::Client.connect(endpoint, headers: { "Authorization" => "Bearer #{@api_key}" })
    end

    def write(conn, event)
      conn.write(JSON.generate(event))
      conn.flush
    end

    # Only a read that fails ends the connection: an event of a form not
    # expected is passed over.
    def read(conn)
      while (message = conn.read)
        event = parse(message)
        handle(event) if event
      end
      gone(:connection_lost)
    rescue StandardError => e
      log { "reader ended: #{e.class}" }
      gone(:connection_lost)
    end

    def handle(event)
      take(event)
    rescue StandardError => e
      log { "event not taken: #{word(event['type'])} #{e.class}" }
    end

    def parse(message)
      event = JSON.parse(message.respond_to?(:buffer) ? message.buffer : message.to_s)
      event if event.is_a?(Hash)
    rescue JSON::ParserError
      nil
    end

    # The close, once, and the provider's word that it closed, for a while.
    # inline: no reader is left, and what comes is read here.
    def goodbye(conn, wait, inline: false)
      return if @goodbye || @gone

      @goodbye = true
      Async::Task.current.with_timeout(wait) do
        write(conn, { "type" => "session.close" })
        if inline
          until @confirmed || !(message = conn.read)
            event = parse(message)
            handle(event) if event && event["type"] == "session.closed"
          end
        else
          @closed.wait until @confirmed || @gone
        end
      end
    rescue StandardError => e
      log { "close not confirmed: #{e.class}" }
    end

    # The connection is closed; one whose close waits is shut underneath.
    def hang_up(conn)
      return unless conn

      late = Async::Task.current.reactor.async do
        sleep(@limits[:exit])
        sever(conn)
      end
      conn.close
    rescue StandardError
      nil
    ensure
      late&.stop
    end

    # The connection is no more: nothing can be written to it. What was
    # said and not given yet is given, unless a closing took care of it.
    def gone(reason)
      return if @gone

      left = @open && !@closing ? @transcript.finish : []
      @gone = true
      @reason ||= reason
      @closing = true
      @out.enqueue(:gone)
      @closed.signal
      @last = Async { give(left) } unless left.empty?
    end

    def finish
      return if @finished

      @finished = true
      @open = false
      @closing = true
      @reason ||= :failed
      settled = @sent ? (@confirmed ? "confirmed" : "not confirmed") : "not begun"
      log { "ended reason=#{@reason} end=#{settled} seconds=#{@seconds.inspect} audio_dropped=#{@dropped} page_dropped=#{@untold} " \
            "silent_chunks=#{@silent} loudest=#{@loudest.inspect} tool_runs=#{@ran.to_i}" }
      forgotten
      @ended.call(self, reason: @reason, confirmed: @confirmed == true, seconds: @seconds, code: @code)
    rescue StandardError => e
      log { "ending failed: #{e.class}" }
    end

    # The responses the backend made are given to be deleted (forget:, id
    # and whether it was seen to end), however the conversation ended.
    def forgotten
      @forget&.call(@made) unless @made.empty?
    rescue StandardError => e
      log { "backend responses not deleted: #{e.class}" }
    end

    # A response the backend made, by its id, and whether it ended.
    def made(id, over = false)
      @made[id] = @made[id] || over if @backend && id.is_a?(String) && id.match?(ID)
    end

    def started(event)
      session = event["session"].is_a?(Hash) ? event["session"] : {}
      log { "started id=#{length_of(session['id'])} store=#{flag(session['store'])} #{@outline.call(session)}" }
      return if @open || @closing
      return close(:store) if session.key?("store") && session["store"] != false
      return close(:model) if session.key?("model") && !same_model?(session["model"])
      return close(:delegation) unless as_asked?(session["delegation"])

      @open = true
      @started_at = @heard_at = @clock.call
      tell({ "type" => "sts_session", "state" => "started" }.merge(@greeting.to_s.strip.empty? ? {} : { "greeting" => true }))
    end

    # The model asked for, or a dated version of it.
    def same_model?(reported, asked = @model)
      reported.is_a?(String) && (reported == asked || reported.start_with?("#{asked}-"))
    end

    # Whether the requests are answered by what was asked for at the start:
    # this side, or the backend with the model named.
    def as_asked?(reported)
      return true unless reported.is_a?(Hash)
      return reported["type"] == "client" unless @backend
      return false unless reported["type"] == "responses"

      model = reported.dig("responses", "model")
      model.nil? || same_model?(model, @backend[:model])
    end

    def heard(speaker, event)
      return unless open?

      now = @clock.call
      @heard_at = now
      first = @transcript.saying(speaker).empty?
      @transcript.add(speaker, event["delta"].to_s, whole(event["start_ms"]), whole(event["end_ms"]), now)
      return shown(event["delta"].to_s, first) unless speaker == :user

      # The provider says nothing as the user begins to speak: their first
      # words do. The page counts from here whether they moved on it.
      tell({ "type" => "sts_vad", "event" => "speech_started" }) if first
      tell({ "type" => "stt_partial", "content" => @transcript.saying(:user) })
    end

    # The assistant's words go to the page as they come, as a reply's do:
    # the first of what it is saying is marked, and each names the stretch
    # of audio it is said in, where there is one.
    def shown(delta, first)
      return if delta.empty?

      @worded = @worded.to_i + delta.size
      message = { "type" => "fragment", "content" => delta }
      message["is_first"] = true if first
      message["segment_id"] = @stretch if @stretch
      tell(message)
    end

    # The provider's audio has no marks of where its speech begins or ends,
    # and comes in silence too: the page's player is given each stretch of
    # speech under a name of its own, from its first sound to a while of
    # silence after its last.
    def spoken(event)
      return unless open? && event["delta"].is_a?(String) && !event["delta"].empty?

      peak, seconds = heard_in(event["delta"])
      return if peak.nil?

      if peak >= SOUND
        lead_in unless @stretch
        @still = 0.0
        @loudest = [@loudest.to_i, peak].max
        @peak = [@peak.to_i, peak].max
      else
        @silent += 1
        return (@lead = (@lead.to_a << event["delta"]).last(LEAD)) unless @stretch

        @still += seconds
      end
      @spoke_at = @clock.call
      @chunks = @chunks.to_i + 1
      @lasting = @lasting.to_f + seconds
      tell({ "type" => "sts_audio_delta", "turn_id" => @stretch, "content" => event["delta"],
             "sample_rate" => RATE })
      hush if @still >= @limits[:speech_gap]
    end

    # A stretch begins with the last of the silence before it.
    def lead_in
      @stretch = SecureRandom.hex(8)
      @began_at = @clock.call
      @lead.to_a.each do |silence|
        tell({ "type" => "sts_audio_delta", "turn_id" => @stretch, "content" => silence, "sample_rate" => RATE })
      end
      @lead = nil
    end

    # The loudest sample in a chunk of audio, and the seconds it lasts; nil
    # where it is not audio.
    def heard_in(content)
      samples = content.unpack1("m0").unpack("s<*")
      samples.empty? ? nil : [samples.map(&:abs).max, samples.size.to_f / RATE]
    rescue ArgumentError
      nil
    end

    # A stretch of the provider's speech is over once no audio came for a while.
    def quiet(now)
      hush if @stretch && now - @spoke_at >= @limits[:speech_gap]
    end

    def hush
      log do
        "speech chunks=#{@chunks} loudest=#{@peak} characters=#{@worded.to_i} " \
          "audio=#{@lasting.to_f.round(2)}s took=#{(@clock.call - @began_at).round(2)}s"
      end
      tell({ "type" => "sts_audio_done", "turn_id" => @stretch })
      @stretch = @chunks = @peak = @worded = @lasting = nil
    end

    def used(event)
      seconds = whole(event.dig("usage", "seconds"))
      @seconds = [@seconds, seconds].compact.max
      ratio = event.dig("context_window", "usage_ratio")
      log { "usage seconds=#{seconds.inspect} context=#{ratio.is_a?(Numeric) ? ratio : 'none'}" }
    end

    # A request to delegate is answered once, with a text that is always
    # the same, and nothing is run for it.
    def delegated(event)
      id = event.dig("delegation", "id")
      if @backend
        made(event.dig("delegation", "response_id"))
        return log do
          "delegation id=#{length_of(id)} target=#{word(event.dig('delegation', 'target'))} " \
            "response=#{length_of(event.dig('delegation', 'response_id'))}"
        end
      end

      now = @clock.call
      answer = if !open? || !id.is_a?(String) || id.empty? then "passed over"
               elsif @answered.key?(id) then "answered before"
               elsif @answered.count { |_, at| now - at < 60 } >= DELEGATION_REPLIES then "not answered"
               else "answered"
               end
      log { "delegation id=#{length_of(id)} #{answer}" }
      return unless answer == "answered"

      @answered[id] = now
      @out.enqueue({ "type" => "session.commentary.append", "delegation_id" => id, "content" => NO_TOOLS })
    end

    # What the backend does for a request, as the provider passes it on.
    # Its calls are run; its text is for the model, and only counted.
    def responded(event)
      inner = event["event"]
      made(inner.dig("response", "id"), OVER.include?(inner["type"])) if inner.is_a?(Hash) && inner["response"].is_a?(Hash)
      id = event["delegation_id"]
      return unless @backend && open? && inner.is_a?(Hash) && id.is_a?(String) && id.match?(ID)

      kind = inner["type"]
      log { "backend event #{word(kind)}" } unless (@kinds ||= {}).key?(kind)
      @kinds[kind] = true
      case kind
      when "response.output_text.delta" then @worked = @worked.to_i + inner["delta"].to_s.size
      when "response.output_item.done" then called(id, inner["item"])
      when *OVER
        log { "backend #{word(kind)} text=(#{@worked.to_i} characters)" }
        @worked = nil
      end
    end

    # A call of the backend's: run where it may be, and answered at once
    # where it may not. Each is answered once. What is kept of a request
    # (its calls, and how many times it went round) is kept to the end.
    def called(id, item)
      return unless item.is_a?(Hash) && item["type"] == "function_call"

      call_id = item["call_id"]
      name = item["name"]
      work = (@works[id] ||= { pending: {}, round: 1, seen: {} })
      return unless call_id.is_a?(String) && call_id.match?(ID) && !work[:seen].key?(call_id)

      work[:seen][call_id] = true
      work[:pending][call_id] = word(name)
      arguments = parsed(item["arguments"])
      now = @clock.call
      @runs.reject! { |at| now - at >= 60 }
      refusal = if !name.is_a?(String) || !name.match?(WORD) || arguments.nil? then NOT_A_CALL
                elsif @runs.size >= TOOL_RUNS then TOO_MANY
                end
      log { "tool call name=#{word(name)} arguments=#{length_of(item['arguments'])} #{refusal ? 'refused' : 'run'}" }
      return result(id, call_id, refusal) if refusal

      @runs << now
      @ran = @ran.to_i + 1
      tell({ "type" => "sts_tool_call", "name" => name, "status" => "running", "call_id" => call_id })
      begin
        @run.call({ delegation: id, call_id: call_id, name: name, arguments: arguments, round: work[:round] },
                  ->(output, image = nil) { @results << [id, call_id, output, image] })
      rescue StandardError => e
        log { "tool not started: #{e.class}" }
        result(id, call_id, NOT_RUN)
      end
    end

    # The arguments of a call as a hash, or nil.
    def parsed(arguments)
      return nil unless arguments.is_a?(String) && arguments.length <= ARGUMENTS

      value = JSON.parse(arguments.strip.empty? ? "{}" : arguments)
      value.is_a?(Hash) ? value : nil
    rescue JSON::ParserError
      nil
    end

    # The result of a call goes to the backend, once, while the
    # conversation is open, and after it the image it came with. Once
    # every call of its request is answered the backend is asked to go on,
    # which it does when its response has ended.
    def result(id, call_id, output, image = nil)
      work = @works[id]
      name = work && work[:pending].delete(call_id)
      return unless name && open?

      text = output.to_s
      tell({ "type" => "sts_tool_call", "name" => name, "status" => text.start_with?("❌") ? "error" : "done",
             "call_id" => call_id })
      picture = pictured(image)
      log { "tool result name=#{name} output=(#{text.length} characters) image=#{picture ? length_of(picture.dig('content', 1, 'image_url')) : 'none'}" }
      answer_call(id, work, { "type" => "function_call_output", "call_id" => call_id, "output" => text[0, OUTPUT] }, picture)
    end

    # The result of a call (item), and its image, to what asked for it.
    def answer_call(_id, work, item, picture)
      @out.enqueue({ "type" => "response.item.create", "event_id" => "evt_#{SecureRandom.hex(12)}", "item" => item })
      @out.enqueue({ "type" => "response.item.create", "event_id" => "evt_#{SecureRandom.hex(12)}", "item" => picture }) if picture
      return unless work[:pending].empty?

      work[:round] += 1
      @out.enqueue({ "type" => "response.create", "event_id" => "evt_#{SecureRandom.hex(12)}" })
    end

    # The image a result came with ({ data_url:, caption: }) as the backend
    # takes one: a message of the user's with what it is and the image.
    # nil where there is none, or it is no image of a size that is taken.
    def pictured(image)
      url = image.is_a?(Hash) ? image[:data_url] : nil
      return nil unless url.is_a?(String) && url.length <= IMAGE && url.match?(PICTURE)

      { "type" => "message", "role" => "user",
        "content" => [{ "type" => "input_text", "text" => image[:caption].to_s[0, OUTPUT] },
                      { "type" => "input_image", "image_url" => url }] }
    end

    def closed(event)
      seconds = whole(event.dig("usage", "seconds"))
      @seconds = [@seconds, seconds].compact.max
      @confirmed = true
      log { "closed reason=#{word(event['reason'])} seconds=#{seconds.inspect}" }
      # The provider closed it by itself: there is nothing to say goodbye to.
      unless @closing
        @code = word(event["reason"])
        gone(:provider)
      end
      @closed.signal
    end

    def failed(event)
      error = event["error"].is_a?(Hash) ? event["error"] : {}
      code = word(error["code"])
      log do
        "error code=#{code} type=#{word(error['type'])} param=#{word(error['param'])} " \
          "message=#{Monadic::Utils::ExtraLogger.error_body(error['message'])}"
      end
      return if @closing

      @errors += 1
      @code = code
      # The backend's settings were not taken: its tools would be missing
      # with nothing said.
      return close(:backend, settle: @open == true) if code == "responses_validation_failed"
      return close(:refused) unless @open
      return close(:errors, settle: true) if @errors > ERRORS

      tell({ "type" => "error", "content" => "Live conversation: the provider reported an error (#{code})." })
    end

    # A message for the page. It waits its turn, so what reads the provider
    # does not wait for the page.
    def tell(message)
      return @untold += 1 if @told.size >= self.class::PAGE_BACKLOG

      @told.enqueue(message)
    end

    # The page is given its messages in order; one that does not go ends
    # nothing.
    def pass
      while (message = @told.dequeue)
        begin
          @page.call(message)
        rescue StandardError => e
          log { "page not told: #{e.class}" }
        end
      end
    end

    # Whether content is base64 of whole 16-bit samples.
    def samples?(content)
      bytes = content.unpack1("m0").bytesize
      bytes.positive? && bytes.even?
    rescue ArgumentError
      false
    end

    # One list at a time, in the order they came.
    def give(list)
      return if list.empty?

      @giving.acquire do
        list.each do |said|
          @said.call(said)
        rescue StandardError => e
          log { "card failed: #{e.class}" }
        end
      end
    end

    def whole(value)
      value.is_a?(Numeric) ? value.round : nil
    end

    def word(value)
      return "none" if value.nil?

      value.is_a?(String) && value.match?(WORD) ? value : "(#{value.to_s.length} characters)"
    end

    def length_of(value)
      value.is_a?(String) ? "(#{value.length} characters)" : "none"
    end

    def flag(value)
      [true, false, nil].include?(value) ? value.inspect : "(other)"
    end

    # A line that cannot be written keeps nothing from going on.
    def log
      Monadic::Utils::ExtraLogger.log { "[Live session=#{@tag}] #{yield}" }
    rescue StandardError
      nil
    end
  end
end
