# frozen_string_literal: true

require 'async'
require 'async/notification'
require_relative 'cdp'
require_relative 'input'
require_relative 'history'

module Monadic
  module WorkScreen
    # The user's inputs on their way to one browser target: a bounded
    # queue, sent in order by a worker of its own, so the page's socket is
    # never held up by the browser.
    #
    # Moves (with a button pressed, or hovering) are merged into the newest
    # one of the same kind; wheel
    # turns at one place are added up; presses, releases, keys and text keep
    # their order. A step Back or Forward (:history) is queued as any input
    # and taken by History. Each command has COMMAND_LIMIT seconds. Before
    # each, the stream says whether the input may still go (allowed), and is
    # told that it goes (on_sending: from then on it may have reached the
    # page, whatever comes of it); after each, it is told of it (on_sent), of a step not taken (on_refused) or
    # of why it failed (on_failed: a fixed reason, never the browser's
    # words, nor anything of the input).
    #
    # What was pressed and not let go (the button, keys) is kept, so that
    # release! lets go of it, on the same target, once the queue is dropped
    # and the command being sent has finished.
    class Relay
      QUEUE_LIMIT = 64
      BYTES_LIMIT = 64 * 1024
      COMMAND_LIMIT = 2

      Item = Struct.new(:kind, :commands, :bytes)

      def initialize(cdp, target, allowed:, on_sent:, on_failed:, on_sending: ->(_kind) {}, on_refused: ->(_reason) {})
        @cdp = cdp
        @target = target
        @allowed = allowed
        @on_sending = on_sending
        @on_sent = on_sent
        @on_failed = on_failed
        @on_refused = on_refused
        @queue = []
        @bytes = 0
        @wake = Async::Notification.new
        @sending = false
        @pressed = nil
        @keys = []
        @stopped = false
      end

      def start
        @worker = Async { work }
        self
      end

      # Queues an input (kind and commands, Input.commands): true, or false
      # when the queue is full (the operation then ends).
      def push(kind, commands)
        return false if @stopped

        item = Item.new(kind, commands, commands.sum { |_, params| params.to_s.bytesize })
        enqueue(item)
      end

      # Queues a step in direction (History::DIRECTIONS), as push does.
      def push_history(direction)
        return false if @stopped || !History::DIRECTIONS.key?(direction)

        enqueue(Item.new(:history, direction, 0))
      end

      def enqueue(item)
        return true if merged?(item)
        return false if @queue.size >= QUEUE_LIMIT || @bytes + item.bytes > BYTES_LIMIT

        @queue << item
        @bytes += item.bytes
        @wake.signal
        true
      end

      # Whether anything is pressed.
      def holding?
        !@pressed.nil? || !@keys.empty?
      end

      def pressed?(name = nil)
        name ? @keys.include?(name) : !@pressed.nil?
      end

      # Drops what is queued, waits for the command being sent, then lets go
      # of what is pressed on the same target. True when nothing is left
      # pressed (or nothing was).
      def release!
        drop
        deadline = clock + COMMAND_LIMIT + 0.5
        sleep 0.01 while @sending && clock < deadline
        return false if @sending

        ok = true
        if @pressed
          ok &&= deliver(*Input.button_release(*@pressed))
          @pressed = nil if ok
        end
        @keys.dup.each do |name|
          sent = deliver(*Input.key_release(name))
          @keys.delete(name) if sent
          ok &&= sent
        end
        ok
      end

      def drop
        @queue.clear
        @bytes = 0
      end

      def stop
        @stopped = true
        drop
        @worker&.stop
      end

      private

      def merged?(item)
        last = @queue.last
        return false unless last && last.kind == item.kind

        case item.kind
        when :move, :hover
          last.commands = item.commands
          true
        when :wheel
          old = last.commands.first[1]
          new = item.commands.first[1]
          return false unless old[:x] == new[:x] && old[:y] == new[:y] && old[:modifiers] == new[:modifiers]

          limit = Input::WHEEL_LIMIT
          old[:deltaX] = (old[:deltaX] + new[:deltaX]).clamp(-limit, limit)
          old[:deltaY] = (old[:deltaY] + new[:deltaY]).clamp(-limit, limit)
          true
        else false
        end
      end

      def work
        loop do
          @wake.wait while @queue.empty?
          item = @queue.shift
          @bytes -= item.bytes
          next drop unless @allowed.call

          @sending = true
          begin
            @on_sending.call(item.kind)
            result = send_item(item)
          ensure
            @sending = false
          end
          if result == :ok
            @on_sent.call(item.kind)
          elsif History::REFUSALS.include?(result)
            @on_refused.call(result)
          elsif result != :dropped
            fail_with(result)
          end
        end
      end

      def fail_with(reason)
        drop
        @on_failed.call(reason)
      end

      # Sends the commands of an input, noting what it presses first (a
      # press that did not answer may have happened) and what it lets go
      # once sent. :ok, or why not ('timeout', 'failed').
      def send_item(item)
        return History.go(@cdp, @target, item.commands, allowed: @allowed) if item.kind == :history

        item.commands.each do |method, params|
          note_press(item.kind, params)
          reason = send_command(method, params)
          return reason unless reason == :ok

          note_release(item.kind, params)
        end
        :ok
      end

      def deliver(method, params)
        send_command(method, params) == :ok
      end

      # The only place a command of the user's operation is sent.
      def send_command(method, params)
        Input.checked!(method, params)
        @cdp.command(method, params, session_id: @target, timeout: COMMAND_LIMIT)
        :ok
      rescue Cdp::Timeout
        'timeout'
      rescue Input::Refused
        'refused'
      rescue StandardError
        'failed'
      end

      def note_press(kind, params)
        case kind
        when :press then @pressed = [params[:x], params[:y]]
        when :move then @pressed = [params[:x], params[:y]] if @pressed
        when :key_down then @keys << params[:key] unless @keys.include?(params[:key])
        end
      end

      def note_release(kind, params)
        case kind
        when :release then @pressed = nil
        when :key_up then @keys.delete(params[:key])
        end
      end

      def clock
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end
  end
end
