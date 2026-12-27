# frozen_string_literal: true

require_relative 'live_bridge'
require_relative 'live_turns'
require_relative 'meta_live_backend'

module Monadic
  # A voice conversation with Meta's realtime voice model. Its session has
  # turns, which the provider finds, and its events are in an envelope
  # ({ event_id, type, message }); the rest is a live bridge's.
  #
  # The key goes in the first frame, so that frame is in no log. The voice
  # model calls no tool: it says that there is work (a delegation, by its id
  # alone), and the work is done here, from what was said, by a chat model
  # with this side's tools (MetaLiveBackend). The voice model is given the
  # result and tells it.
  class MetaLiveBridge < LiveBridge
    URL = "wss://api.meta.ai/v1/voice/realtime"
    VOICE = "jade"
    # Audio may come faster than it is heard.
    PAGE_BACKLOG = 5_000
    # Milliseconds of silence that end the user's turn, of the ones the
    # provider takes.
    DELAYS = [200, 400, 600, 800, 1000].freeze
    DELAY = 600
    # Seconds without audio of the microphone after which silence is sent:
    # the provider drops a connection that sends nothing for two minutes.
    KEEP = 20
    SILENCE = [("\0\0" * (RATE / 25))].pack("m0")
    # Tokens of one item given to the voice model.
    ITEM_TOKENS = 1_024
    # Requests of one work, and the tokens of the conversation it is given.
    ROUNDS = 8
    WORK_TOKENS = 16_000
    # Seconds a work waits for the text of what the user said last.
    WORDS_WAIT = 3
    WORK_FAILED = "The work could not be done. Tell the user so in a few words, and make up no result."
    NOT_HEARD = "The user's last words did not arrive, so nothing was done. Ask the user to say it again."

    class << self
      # The first frame: the model, the key and the settings, which stay as
      # they are for the session.
      def handshake(model:, api_key:, instructions:, voice: nil, delay: nil, delegation: nil, history: [])
        format = { "type" => "audio/pcm", "rate" => self::RATE }
        session = {
          "instructions" => instructions.to_s.strip,
          "audio" => {
            "input" => { "format" => format,
                         "turn_detection" => { "create_response" => true,
                                               "vad_settings" => { "type" => "native_vad", "endpointing_delay_ms" => delay_of(delay) } } },
            "output" => { "format" => format, "voice" => voice || VOICE }
          }
        }
        session.merge!("delegation" => { "type" => "CLIENT" }, "delegation_instructions" => delegation) if delegation
        session["preseeded_history"] = history unless history.empty?
        { "model" => model, "authorization" => { "access_token" => api_key }, "session" => session }
      end

      # The nearest of the silences the provider takes.
      def delay_of(value)
        ms = value.to_i
        ms.positive? ? DELAYS.min_by { |one| (one - ms).abs } : DELAY
      end

      # What was said before, as the provider takes it.
      def input_of(said, greeting: nil)
        recent(said, self::INPUT_TOKENS - tokens_about(greeting)).map { |role, text| { "role" => role, "text" => text } }
      end

      # The latest of said that fit in tokens, in their order.
      def recent(said, tokens)
        said.reverse_each.take_while { |_, text| (tokens -= tokens_about(text)) >= 0 }.first(self::INPUT_MESSAGES).reverse
      end

      # text, cut to the tokens of one item.
      def cut(text)
        text = text.to_s.strip
        text = text[0, (text.length * 0.9).floor] while tokens_about(text) > ITEM_TOKENS
        text
      end
    end

    # voice, delay: of the assistant's speech, and the silence that ends the
    # user's. said_before: the conversation before this one ([role, text]).
    # worker: does the work of the backend (MetaLiveBackend). tools_on:
    # says whether the conversation's Tools are on now.
    def initialize(voice: nil, delay: nil, said_before: [], worker: nil, tools_on: -> { true }, **given)
      super(**given)
      @voice = voice
      @delay = delay
      @said_before = said_before
      @worker = worker
      @tools_on = tools_on
      @backend = nil unless worker
      @transcript = LiveTurns.new
      @jobs = {}
      @replies = Thread::Queue.new
      @threads = []
    end

    def take(envelope)
      event = envelope["message"].is_a?(Hash) ? envelope["message"] : envelope
      case event["type"]
      when "session.created" then started(event)
      when "input_audio_buffer.speech_started" then user_began
      when "input_audio_buffer.speech_stopped", "input_audio_buffer.committed" then @heard_at = @clock.call
      when "conversation.item.input_audio_transcription.delta" then user_saying(event["delta"].to_s)
      when "conversation.item.input_audio_transcription.completed" then user_said(event["transcript"].to_s)
      when "response.created" then replying
      when "response.output_audio.delta" then spoken(event)
      when "response.output_audio_transcript.delta" then worded(event["delta"].to_s)
      when "response.output_audio_transcript.done" then said_whole(event["transcript"].to_s)
      when "response.done" then replied(event)
      when "conversation.delegation.created" then delegated(event)
      when "safety_violation" then held_back(event)
      when "error" then refused(event["error"].is_a?(Hash) ? event["error"] : event)
      else
        kind = word(event["type"])
        log { "event #{kind}" } unless (@kinds ||= {}).key?(kind)
        @kinds[kind] = true
      end
    end

    # The connection is kept while the microphone gives nothing.
    def tick(now = @clock.call)
      if open? && now - (@sent_at || @started_at) >= KEEP
        @sent_at = now
        @out.enqueue(audio_event(SILENCE))
      end
      super
    end

    def audio(content)
      @sent_at = @clock.call if open?
      super
    end

    # What the tools gave, what the backend answered, and the works that
    # waited for the user's words.
    def answers
      super
      heed(*@replies.pop(true)) until @replies.empty?
      @jobs.each { |id, job| begin_work(id, job) if job[:asked_at] && ready?(job) }
    end

    private

    def connect
      endpoint = Async::HTTP::Endpoint.parse(URL, alpn_protocols: ["http/1.1"])
      Async::WebSocket::Client.connect(endpoint)
    end

    def opening
      self.class.handshake(model: @model, api_key: @api_key, instructions: @instructions, voice: @voice, delay: @delay,
                           delegation: @backend && @backend[:policy], history: @history)
    end

    def sent(type, fields = {})
      { "event_id" => "evt_#{SecureRandom.hex(12)}", "type" => type, "message" => { "type" => type }.merge(fields) }
    end

    def audio_event(content) = sent("input_audio_buffer.append", "audio" => content)

    # The provider has no word for the end: the connection is closed.
    def goodbye(_conn, _wait, inline: false)
      @goodbye = @confirmed = true
    end

    def finish
      @threads.each(&:kill)
      super
    end

    def started(event)
      session = event["session"].is_a?(Hash) ? event["session"] : {}
      model = session["model"] || event["model"]
      log { "started #{@outline.call(event.except('type'))}" }
      return if @open || @closing
      return close(:model) if model && !same_model?(model)

      @open = true
      @started_at = @heard_at = @clock.call
      greeted = !@greeting.to_s.strip.empty?
      tell({ "type" => "sts_session", "state" => "started" }.merge(greeted ? { "greeting" => true } : {}))
      return unless greeted

      instruct(@greeting)
      @out.enqueue(sent("response.create"))
    end

    def instruct(text)
      @out.enqueue(sent("conversation.item.create",
                        "item" => { "type" => "instruction", "role" => "developer",
                                    "content" => [{ "type" => "input_text", "text" => self.class.cut(text) }] }))
    end

    # The user began to speak: what the assistant was saying stops, what is
    # left of it on the page too, and what still comes of it is dropped.
    def user_began
      return unless open?

      @heard_at = @clock.call
      @transcript.settle(:assistant, nil, @heard_at) if @transcript.waiting?(:assistant)
      @transcript.begin(:user, @heard_at)
      tell({ "type" => "sts_vad", "event" => "speech_started" })
      tell({ "type" => "sts_audio_cancelled", "turn_id" => @latest }) if @latest
      @stretch = @latest = nil
    end

    def user_saying(delta)
      return if delta.empty? || !open?

      @heard_at = @clock.call
      @transcript.add(:user, delta, @heard_at)
      tell({ "type" => "stt_partial", "content" => @transcript.saying(:user) })
    end

    def user_said(text)
      return unless open?

      @heard_at = @clock.call
      @transcript.settle(:user, text, @heard_at)
    end

    def replying
      return unless open?

      @heard_at = @clock.call
      @transcript.begin(:assistant, @heard_at)
      @stretch = @latest = SecureRandom.hex(8)
      @worded = false
    end

    def spoken(event)
      return unless open? && @stretch && event["delta"].is_a?(String) && !event["delta"].empty?

      @heard_at = @clock.call
      tell({ "type" => "sts_audio_delta", "turn_id" => @stretch, "content" => event["delta"], "sample_rate" => RATE })
    end

    def worded(delta)
      return if delta.empty? || !open? || @stretch.nil?

      @transcript.add(:assistant, delta, @clock.call)
      tell({ "type" => "fragment", "content" => delta, "segment_id" => @stretch }.merge(@worded ? {} : { "is_first" => true }))
      @worded = true
    end

    # A reply whose words came in no pieces is shown whole.
    def said_whole(text)
      worded(text) unless @worded
    end

    def replied(event)
      status = event["status"] || (event["response"].is_a?(Hash) ? event["response"]["status"] : nil)
      log { "reply #{word(status)}" }
      return unless @stretch

      @heard_at = @clock.call
      @transcript.settle(:assistant, nil, @heard_at)
      tell({ "type" => "sts_audio_done", "turn_id" => @stretch })
      @stretch = nil
    end

    # Its stretches are the provider's replies.
    def quiet(_now) = nil

    # Its errors have a type, and a code only sometimes.
    def refused(error)
      failed({ "error" => error.merge("code" => error["code"] || error["type"]) })
    end

    def held_back(event)
      log { "held back #{word(event['violation_type'])}" }
      tell({ "type" => "error", "content" => "Live conversation: the provider held back what was said." }) if open?
    end

    # ---- The work ----

    # The voice model hands work over, once for an id. It begins when the
    # words of the user's last turn are whole.
    def delegated(event)
      id = event["delegation_id"]
      now = @clock.call
      return unless open? && id.is_a?(String) && id.match?(ID) && !@answered.key?(id)

      asked = @answered.count { |_, at| now - at < 60 }
      @answered[id] = now
      log { "delegation id=#{length_of(id)}" }
      return hand_back(id, @backend ? WORK_FAILED : NO_TOOLS) if @backend.nil? || asked >= DELEGATION_REPLIES

      @jobs[id] = { asked_at: now, round: 0 }
    end

    def ready?(job)
      !@transcript.waiting?(:user) || @clock.call - job[:asked_at] >= WORDS_WAIT
    end

    def begin_work(id, job)
      asked_at = job[:asked_at]
      job[:asked_at] = nil
      if @transcript.wordless?(:user, asked_at)
        @jobs.delete(id)
        return hand_back(id, NOT_HEARD)
      end
      job[:input] = @worker.input_of(self.class.recent(@said_before + @transcript.so_far, WORK_TOKENS))
      ask(id, job)
    end

    # Nothing is sent once Tools was turned off.
    def ask(id, job)
      unless @tools_on.call
        @jobs.delete(id)
        return hand_back(id, NO_TOOLS)
      end
      job[:round] += 1
      input = job[:input].dup
      last = job[:round] >= ROUNDS
      @threads.select!(&:alive?)
      @threads << Thread.new { @replies << [id, @worker.ask(input, last: last)] }
    end

    # The backend answered: its calls are run, or its text is given back.
    def heed(id, reply)
      job = @jobs[id] or return
      return unless open?

      log { "backend round=#{job[:round]} calls=#{reply.calls.to_a.size} text=(#{reply.text.to_s.length} characters) error=#{reply.error || 'none'}" }
      calls = reply.calls.to_a.select { |call| call["call_id"].is_a?(String) && call["call_id"].match?(ID) }.uniq { |call| call["call_id"] }
      if reply.error || calls.empty? || job[:round] >= ROUNDS
        @jobs.delete(id)
        return hand_back(id, reply.error || reply.text.to_s.strip.empty? ? WORK_FAILED : reply.text)
      end
      job[:input] += reply.items
      job[:left] = calls.size
      calls.each { |call| called(id, call) }
    end

    # The backend goes on once each of its calls has a result.
    def answer_call(id, _work, item, picture)
      job = @jobs[id] or return
      job[:input] << item
      (job[:pictures] ||= []) << picture.except("type") if picture
      return unless (job[:left] -= 1).zero?

      job[:input].concat(job.delete(:pictures).to_a)
      ask(id, job)
    end

    # The result of a work goes to the voice model, which tells it.
    def hand_back(id, text)
      @out.enqueue(sent("conversation.item.create",
                        "item" => { "type" => "commentary", "role" => "delegation_output", "delegation_id" => id,
                                    "content" => [{ "type" => "input_text", "text" => self.class.cut(text) }] }))
      @out.enqueue(sent("response.create"))
    end
  end
end
