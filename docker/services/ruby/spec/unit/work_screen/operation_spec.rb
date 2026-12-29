# frozen_string_literal: true

require_relative "../../spec_helper"
require "async"
require "async/queue"
require "securerandom"
require "stringio"
require_relative "../../../lib/monadic/utils/websocket/connection_manager"
require_relative "../../../lib/monadic/work_screen"
require_relative "../../../lib/monadic/workbench/observation"

# The user operates the chat's browser from the work screen socket, with a
# fake page socket and a fake CDP connection.
RSpec.describe "Operating the work screen's browser" do
  # The page's side of the socket.
  class OperationPageSocket
    attr_reader :sent

    def initialize
      @inbox = Async::Queue.new
      @sent = []
      @closed = false
    end

    def say(message) = @inbox.enqueue(message.is_a?(String) ? message : JSON.generate(message))
    def hang_up = @inbox.enqueue(nil)
    def read = @inbox.dequeue

    def read_first(limit:, seconds:)
      text = Async::Task.current.with_timeout(seconds) { read }
      text unless text.nil? || text.bytesize > limit
    rescue Async::TimeoutError
      nil
    end
    def write(text) = @sent << JSON.parse(text)
    def closed? = @closed

    def close
      @closed = true
      hang_up
    end

    def of(type) = @sent.select { |m| m['type'] == type }
    def operation(state) = of('operation').select { |m| m['state'] == state }
  end

  # A browser's CDP connection. Frames carry the metadata a screencast
  # gives; behave can make a command fail, time out or wait. Every command
  # is recorded with what was held when it came (seen).
  class OperationCdp
    attr_reader :commands, :notices
    attr_accessor :behave, :seen, :history, :page_height, :page_top, :cursor_answer

    def initialize
      @commands = []
      @notices = []
      @events = Async::Queue.new
      @frame = nil
      @closed = false
      @behave = nil
      @seen = nil
    end

    def command(method, params = {}, session_id: nil, timeout: 10)
      raise Monadic::WorkScreen::Cdp::Error, 'closed' if @closed

      @commands << [method, params, session_id]
      @seen&.call(method, params)
      behave&.call(method, params)
      case method
      when 'Target.attachToTarget' then { 'sessionId' => "S-#{params[:targetId]}" }
      when 'Page.getLayoutMetrics'
        content = { 'width' => 1000 }
        content['height'] = page_height if page_height
        { 'cssVisualViewport' => { 'pageX' => 0, 'pageY' => page_top || 0, 'clientWidth' => 1000, 'clientHeight' => 500 },
          'contentSize' => { 'width' => 1000 }, 'cssContentSize' => content }
      when 'Page.captureScreenshot' then { 'data' => 'FIRST' }
      when 'Target.getTargetInfo'
        { 'targetInfo' => { 'url' => 'https://example.com/form?q=1', 'title' => 'Form' } }
      when 'Page.getNavigationHistory' then history || {}
      when 'Page.createIsolatedWorld' then { 'executionContextId' => 41 }
      when 'Runtime.evaluate' then cursor_answer || { 'result' => { 'type' => 'string', 'value' => 'pointer' } }
      else {}
      end
    end

    def notify(method, params = {}, session_id: nil) = @notices << [method, params, session_id]

    def frame(data, metadata = { 'deviceWidth' => 800, 'deviceHeight' => 400, 'offsetTop' => 0, 'pageScaleFactor' => 1 })
      fresh = @frame.nil?
      @frame = { session: 'S-W1', data: data, metadata: metadata }
      @events.enqueue(:frame) if fresh
    end

    def event(message) = @events.enqueue(message)

    def latest_frame
      frame = @frame
      @frame = nil
      frame
    end

    def next_event(timeout)
      Async::Task.current.with_timeout(timeout) { @events.dequeue }
    rescue Async::TimeoutError
      nil
    end

    def closed? = @closed
    def close = (@closed = true)

    def inputs = @commands.select { |c| c[0].start_with?('Input.') }
    def sent(method) = @commands.select { |c| c[0] == method }
  end

  let(:owner) { MonadicSharedTools::BrowserOwner }
  let(:operator) { MonadicSharedTools::BrowserOperator }
  let(:socket) { OperationPageSocket.new }
  let(:cdps) { [] }
  let(:session) { { chat_id: 'chat-1' } }
  let(:threads) { [] }
  # What the fake browser says of its history (Page.getNavigationHistory).
  let(:nav_history) { nil }

  before do
    owner.reset!
    operator.reset!
    operator.enabled = true
    stub_const('Monadic::WorkScreen::Stream::REFUSAL_GAP', 0)
    Monadic::WorkScreen::Tokens.reset!
    Monadic::WorkScreen::Stream.reset!
    allow(owner).to receive(:observe).and_return({ sessions: [], max: 3 })
    allow(owner).to receive(:start_worker)
    allow(owner).to receive(:close_later)
    allow(Monadic::WorkScreen).to receive(:available?).and_return(true)
    WebSocketHelper.register_live_session('tab-1', session, 7)
    epoch = owner.epoch('chat-1')
    owner.begin_start('chat-1', epoch)
    owner.finish_start('chat-1', 'wd-1', epoch, window: 'W1')
  end

  after do
    threads.each do |t|
      t.kill
      t.join(1)
    end
    WebSocketHelper.unregister_live_session('tab-1', 7)
    operator.reset!
    operator.enabled = true
  end

  def stream_for(page = socket)
    Monadic::WorkScreen::Stream.new(page, connector: lambda { |_url|
      OperationCdp.new.tap do |c|
        c.history = nav_history
        cdps << c
      end
    })
  end

  def wait_until(limit = 3)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + limit
    sleep 0.01 until yield || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    expect(yield).to be_truthy
  end

  # Runs a stream for tab-1 on the chat's browser until the first frame is
  # drawn, then the block (with the frame), then hangs up.
  def operating(page = socket, subscribe: true)
    Sync do |task|
      runner = task.async { stream_for(page).run }
      begin
        page.say(type: 'auth', token: Monadic::WorkScreen::Tokens.issue('tab-1', 7))
        frame = nil
        if subscribe
          page.say(type: 'subscribe', browser: 1)
          wait_until { page.of('frame').any? }
          frame = page.of('frame').first
          page.say(type: 'frame-consumed', stream: frame['stream'], n: frame['n'])
        end
        yield frame
        page.hang_up
        task.with_timeout(5) { runner.wait }
      ensure
        runner.stop
      end
    end
  end

  def mouse(frame, action, x: 0.5, y: 0.5, clicks: 1, modifiers: 0, buttons: action == 'up' ? 0 : 1)
    { type: 'mouse', stream: frame['stream'], n: frame['n'], action: action, x: x, y: y, clicks: clicks,
      modifiers: modifiers, buttons: buttons }
  end

  def key(frame, action, name, modifiers: 0)
    { type: 'key', stream: frame['stream'], n: frame['n'], action: action, key: name, modifiers: modifiers }
  end

  def text(frame, value, n: frame['n'])
    { type: 'text', stream: frame['stream'], n: n, text: value }
  end

  def history(frame, direction, n: frame['n'])
    { type: 'history', stream: frame['stream'], n: n, direction: direction }
  end

  # Draws the next screencast frame (with metadata) and returns it.
  def next_frame(cdp, page = socket, metadata = nil)
    count = page.of('frame').size
    metadata ? cdp.frame('NEXT', metadata) : cdp.frame('NEXT')
    wait_until { page.of('frame').size > count }
    frame = page.of('frame').last
    page.say(type: 'frame-consumed', stream: frame['stream'], n: frame['n'])
    frame
  end

  it 'is off unless turned on: inputs are refused, and the browser is only watched as before' do
    operator.enabled = false
    operating do |frame|
      socket.say(mouse(frame, 'down'))
      wait_until { socket.operation('refused').any? }
    end
    expect(socket.operation('refused').first['reason']).to eq('disabled')
    methods = cdps.first.commands.map(&:first)
    expect(methods).not_to include('Page.enable', 'Fetch.enable', 'Browser.setDownloadBehavior')
    expect(cdps.first.inputs).to be_empty
  end

  it 'turns a press, drag and release into mouse events at the place on the frame drawn' do
    operating do |first|
      # The first still shows the viewport (1000 × 500 CSS pixels).
      socket.say(mouse(first, 'down', x: 0.25, y: 0.5))
      wait_until { cdps.first.inputs.any? }
      expect(socket.operation('active').size).to eq(1)
      frame = next_frame(cdps.first)
      socket.say(mouse(frame, 'move', x: 0.5, y: 0.5))
      socket.say(mouse(frame, 'up', x: 0.5, y: 0.5))
      wait_until { cdps.first.inputs.size == 3 }
    end
    events = cdps.first.inputs.map { |_, params, session| [params[:type], params[:x], params[:y], session] }
    expect(events).to eq([['mousePressed', 250.0, 250.0, 'S-W1'], ['mouseMoved', 400.0, 200.0, 'S-W1'],
                          ['mouseReleased', 400.0, 200.0, 'S-W1']])
  end

  describe 'an application the browser runs' do
    let(:app) do
      Struct.new(:window, :name, :path, :used, :newer) do
        attr_writer :in_front

        def alive? = true
        def on_end = nil
        def stop = nil
        def used! = self.used = true
      end.new('W1', 'Timer', 'Timer/index.html', false, false)
    end

    before { owner.show_app('chat-1', 'wd-1', app) }

    it 'is acted on once an input went to it, not by looking at it' do
      operating do |frame|
        socket.say(mouse(frame, 'move'))
        sleep 0.2
        expect(app.used).to be(false)
        socket.say(mouse(frame, 'down'))
        wait_until { app.used }
      end
    end

    it 'is acted on by an input that was going when a reply took the operation' do
      operating do |frame|
        relay_command = cdps.first.method(:command)
        allow(cdps.first).to receive(:command) do |name, *args, **options|
          operator.reply_begins('chat-1', 'r1') if name == 'Input.dispatchMouseEvent'
          relay_command.call(name, *args, **options)
        end
        socket.say(mouse(frame, 'down'))
        wait_until { socket.operation('ended').any? }
        expect(app.used).to be(true)
        expect(operator.pending_notice('chat-1')).to be_nil
      end
    end

    it 'is not acted on by an input that is refused' do
      operator.reply_begins('chat-1', 'r1')
      operating do |frame|
        socket.say(mouse(frame, 'down'))
        wait_until { socket.operation('refused').any? }
      end
      expect(app.used).to be(false)
    end

    it 'is acted on by the answer to its dialog' do
      operating do |frame|
        cdps.first.event('method' => 'Page.javascriptDialogOpening', 'sessionId' => 'S-W1',
                         'params' => { 'type' => 'confirm', 'message' => 'Reset?', 'url' => 'https://example.com/' })
        wait_until { socket.of('dialog').any? }
        expect(app.used).to be(false)
        socket.say(type: 'dialog-answer', stream: frame['stream'], id: socket.of('dialog').first['id'], accept: true,
                   text: '')
        wait_until { app.used }
      end
    end

    it 'has a newer version said to the page, and no longer once it has none' do
      operating do |frame|
        app.newer = true
        wait_until { socket.of('newer').size == 1 }
        app.newer = false
        wait_until { socket.of('newer').size == 2 }
        expect(socket.of('newer').map { |m| m.values_at('stream', 'newer') }).to eq([[frame['stream'], true], [frame['stream'], false]])
      end
    end
  end

  it 'sends no hover, and no release of what was not pressed' do
    operating do |frame|
      socket.say(mouse(frame, 'move'))
      socket.say(mouse(frame, 'up'))
      socket.say(key(frame, 'up', 'Enter'))
      sleep 0.3
    end
    expect(cdps.first.inputs).to be_empty
    expect(operator.pending_notice('chat-1')).to be_nil
  end

  it 'types text and the editing keys, and an edit shortcut only with Ctrl' do
    operating do |frame|
      socket.say(text(frame, 'hello'))
      socket.say(key(frame, 'down', 'Enter'))
      socket.say(key(frame, 'up', 'Enter'))
      socket.say(key(frame, 'down', 'a', modifiers: Monadic::WorkScreen::Input::CTRL))
      socket.say(key(frame, 'up', 'a', modifiers: Monadic::WorkScreen::Input::CTRL))
      wait_until { cdps.first.inputs.size == 5 }
      socket.say(key(frame, 'down', 'a'))
      wait_until { socket.operation('refused').any? }
    end
    sent = cdps.first.inputs.map { |method, params| [method, params[:type], params[:text], params[:commands]] }
    expect(sent).to eq([['Input.insertText', nil, 'hello', nil], ['Input.dispatchKeyEvent', 'keyDown', "\r", nil],
                        ['Input.dispatchKeyEvent', 'keyUp', nil, nil],
                        ['Input.dispatchKeyEvent', 'rawKeyDown', nil, ['selectAll']],
                        ['Input.dispatchKeyEvent', 'keyUp', nil, nil]])
    expect(socket.operation('refused').last['reason']).to eq('refused')
  end

  it 'refuses an input on a frame of a page no longer shown, or of a size no longer shown' do
    operating do |frame|
      cdps.first.event('method' => 'Page.frameNavigated', 'sessionId' => 'S-W1',
                       'params' => { 'frame' => { 'id' => 'F', 'url' => 'https://example.com/next' } })
      sleep 0.2
      socket.say(mouse(frame, 'down'))
      wait_until { socket.operation('refused').any? }
      expect(socket.operation('refused').last['reason']).to eq('input_stale')
      fresh = next_frame(cdps.first)
      socket.say(mouse(fresh, 'down'))
      wait_until { cdps.first.inputs.size == 1 }
      resized = next_frame(cdps.first, socket, { 'deviceWidth' => 600, 'deviceHeight' => 400 })
      socket.say(mouse(fresh, 'move'))
      wait_until { socket.operation('ended').any? || socket.operation('refused').size > 1 }
      socket.say(mouse(resized, 'up'))
      wait_until { cdps.first.inputs.size == 2 }
    end
    expect(cdps.first.inputs.map { |_, p| p[:type] }).to eq(%w[mousePressed mouseReleased])
  end

  it 'takes an input on a frame of the page shown however many frames came after it within the age' do
    operating do
      seen = next_frame(cdps.first)
      20.times { next_frame(cdps.first) }
      socket.say(mouse(seen, 'down'))
      wait_until { cdps.first.inputs.size == 1 }
      socket.say(mouse(seen, 'up'))
      wait_until { cdps.first.inputs.size == 2 }
    end
    expect(cdps.first.inputs.map { |_, p| p[:type] }).to eq(%w[mousePressed mouseReleased])
    expect(socket.operation('refused')).to be_empty
  end

  it 'refuses an input on a frame still kept but sent longer ago than the age, unless it is the newest' do
    stub_const('Monadic::WorkScreen::Stream::TRANSFORM_AGE', 0.3)
    operating do
      seen = next_frame(cdps.first)
      newest = next_frame(cdps.first)
      sleep 0.5
      socket.say(mouse(seen, 'down'))
      wait_until { socket.operation('refused').any? }
      socket.say(mouse(newest, 'down'))
      wait_until { cdps.first.inputs.size == 1 }
      socket.say(mouse(newest, 'up'))
      wait_until { cdps.first.inputs.size == 2 }
    end
    expect(socket.operation('refused').map { |m| m['reason'] }).to eq(['input_stale'])
  end

  it 'drops a pointer passing over a frame no longer shown without a word, and refuses a press there' do
    operating do |frame|
      cdps.first.event('method' => 'Page.frameNavigated', 'sessionId' => 'S-W1',
                       'params' => { 'frame' => { 'id' => 'F', 'url' => 'https://example.com/next' } })
      sleep 0.2
      socket.say(mouse(frame, 'move', buttons: 0))
      sleep 0.3
      expect(socket.operation('refused')).to be_empty
      socket.say(mouse(frame, 'down'))
      wait_until { socket.operation('refused').any? }
    end
    expect(socket.operation('refused').map { |m| m['reason'] }).to eq(['input_stale'])
    expect(cdps.first.inputs).to be_empty
  end

  it 'lets go of the button when the release comes on a frame no longer shown' do
    operating do |frame|
      socket.say(mouse(frame, 'down'))
      wait_until { cdps.first.inputs.size == 1 }
      cdps.first.event('method' => 'Page.frameNavigated', 'sessionId' => 'S-W1',
                       'params' => { 'frame' => { 'id' => 'F', 'url' => 'https://example.com/next' } })
      sleep 0.2
      socket.say(mouse(frame, 'up'))
      wait_until { socket.operation('ended').any? }
    end
    expect(socket.operation('ended').first['reason']).to eq('input_stale')
    expect(cdps.first.inputs.map { |_, p, s| [p[:type], s] }).to eq([%w[mousePressed S-W1], %w[mouseReleased S-W1]])
  end

  it 'keeps the browser from closing when idle only by inputs sent, and counts them for the agent' do
    allow(owner).to receive(:holds?).and_call_original
    operating do |frame|
      sleep 0.3
      expect(owner).not_to have_received(:holds?)
      socket.say(text(frame, 'x'))
      wait_until { cdps.first.inputs.any? }
      wait_until { operator.pending_notice('chat-1') }
      expect(owner).to have_received(:holds?).with('chat-1', 'wd-1', owner.epoch('chat-1')).at_least(:once)
      wait_until { operator.pending_notice('chat-1').url }
    end
    notice = operator.pending_notice('chat-1')
    expect(notice.count).to eq(1)
    expect(Monadic::Workbench::Observation.operated_browser(notice))
      .to eq('url' => 'https://example.com/form', 'title' => 'Form')
  end

  it 'ends the operation when the user ends it, letting go of what was held' do
    operating do |frame|
      socket.say(key(frame, 'down', 'ArrowDown'))
      socket.say(mouse(frame, 'down'))
      wait_until { cdps.first.inputs.size == 2 }
      socket.say(type: 'operation-end', stream: frame['stream'])
      wait_until { socket.operation('ended').any? }
      expect(socket.operation('ended').first['reason']).to eq('user')
    end
    released = cdps.first.inputs.last(2).map { |_, p, s| [p[:type], p[:key], s] }
    expect(released).to contain_exactly(['mouseReleased', nil, 'S-W1'], ['keyUp', 'ArrowDown', 'S-W1'])
  end

  # code-security pin 1: the relay sends Input methods only.
  describe 'what the relay sends' do
    it 'sends no method but the input ones, with no parameter of its own choosing' do
      input = Monadic::WorkScreen::Input
      expect(input::METHODS).to eq(%w[Input.dispatchMouseEvent Input.dispatchKeyEvent Input.insertText])
      probes = [['Runtime.evaluate', { expression: '1' }], ['Page.navigate', { url: 'https://example.com/' }],
                ['Target.createTarget', { url: 'about:blank' }], ['Browser.setDownloadBehavior', { behavior: 'allow' }],
                ['Input.dispatchMouseEvent', { type: 'mousePressed', x: 1, y: 1, url: 'x' }],
                ['Input.insertText', { text: 'a', extra: 1 }],
                ['Input.dispatchKeyEvent', { type: 'char', text: 'a' }],
                ['Input.dispatchKeyEvent', { type: 'rawKeyDown', commands: ['insertText'] }]]
      cdp = OperationCdp.new
      failures = []
      Sync do
        relay = Monadic::WorkScreen::Relay.new(cdp, 'S-W1', allowed: -> { true }, on_sent: ->(_) {},
                                                            on_failed: ->(reason) { failures << reason }).start
        probes.each { |method, params| relay.push(:text, [[method, params]]) }
        sleep 0.2
        relay.stop
      end
      probes.each { |method, params| expect { input.checked!(method, params) }.to raise_error(input::Refused) }
      expect(cdp.commands).to be_empty
      expect(failures).to all(eq('refused'))
    end

    it 'ends a socket whose page names a method or adds a field, before anything reaches the browser' do
      probes = [{ type: 'Runtime.evaluate', expression: '1' }, { type: 'Page.navigate', url: 'https://example.com/' },
                { type: 'Target.createTarget' }, { type: 'Browser.setDownloadBehavior', behavior: 'allow' }]
      operating do |frame|
        probes += [mouse(frame, 'down').merge(method: 'Runtime.evaluate'), text(frame, 'a').merge(params: { url: 'x' }),
                   key(frame, 'down', 'Enter').merge(code: 'KeyQ'), mouse(frame, 'down', x: 2)]
      end
      probes.each do |probe|
        page = OperationPageSocket.new
        operating(page) do |frame|
          page.say(probe)
          page.say(mouse(frame, 'down'))
          sleep 0.2
        end
        expect(page.of('operation')).to be_empty
      end
      setup = %w[Target.attachToTarget Page.enable Fetch.enable Page.setInterceptFileChooserDialog
                 Browser.setDownloadBehavior Page.getLayoutMetrics Page.captureScreenshot Page.startScreencast
                 Page.getNavigationHistory Target.getTargetInfo]
      cdps.each { |cdp| expect(cdp.commands.map(&:first) - setup).to be_empty }
    end

    it 'sends every input with the methods and parameters it may have' do
      input = Monadic::WorkScreen::Input
      operating do |frame|
        socket.say(mouse(frame, 'down', modifiers: input::SHIFT))
        socket.say(mouse(frame, 'move'))
        socket.say(mouse(frame, 'up', clicks: 2))
        socket.say({ type: 'wheel', stream: frame['stream'], n: frame['n'], x: 0.1, y: 0.1, dx: 0, dy: 99_999,
                     modifiers: 0 })
        input::KEYS.each_key do |name|
          socket.say(key(frame, 'down', name, modifiers: input::CTRL))
          socket.say(key(frame, 'up', name, modifiers: input::CTRL))
        end
        socket.say(text(frame, "日本語の\n入力"))
        wait_until { cdps.first.inputs.size == 4 + (input::KEYS.size * 2) + 1 }
      end
      cdps.first.inputs.each do |method, params|
        expect(input.checked!(method, params)).to be(true)
      end
      wheel = cdps.first.inputs.find { |_, p| p[:type] == 'mouseWheel' }
      expect(wheel[1][:deltaY]).to eq(input::WHEEL_LIMIT)
    end
  end

  # code-security pin 2: what was typed never leaves the relay.
  describe 'what the user typed' do
    let(:marker) { "mk#{SecureRandom.hex(8)}" }
    let(:logged) { [] }

    around do |example|
      out = StringIO.new
      err = StringIO.new
      stdout = $stdout
      stderr = $stderr
      $stdout = out
      $stderr = err
      begin
        example.run
      ensure
        $stdout = stdout
        $stderr = stderr
      end
      @printed = out.string + err.string
    end

    before do
      logger = Monadic::Utils::ExtraLogger
      allow(logger).to receive(:enabled?).and_return(true)
      allow(logger).to receive(:log) { |message = nil, &block| logged << (block ? block.call : message).to_s }
    end

    # The marker as text, as keys and as a paste (the same text input).
    def type_marker(frame, n: frame['n'])
      socket.say(text(frame, marker, n: n))
      socket.say(text(frame, "#{marker} pasted", n: n))
    end

    def nowhere_but_the_browser(cdp = cdps.first)
      places = { 'page frames' => JSON.generate(socket.sent), 'logs' => logged.join("\n"),
                 'notice' => operator.pending_notice('chat-1').to_a.join(' '), 'session' => session.to_s,
                 'printed' => @printed.to_s }
      notice = operator.pending_notice('chat-1')
      places['observation'] = JSON.generate(Monadic::Workbench::Observation.operated_browser(notice)) if notice
      places['cdp errors'] = cdp ? cdp.notices.to_s : ''
      places.each { |where, content| expect(content.include?(marker)).to be(false), "the marker was found in #{where}" }
    end

    it 'is refused when too long, without its content' do
      operating do |frame|
        socket.say(text(frame, marker + ('x' * Monadic::WorkScreen::Input::TEXT_CHARS)))
        wait_until { socket.operation('refused').any? }
      end
      expect(socket.operation('refused').first['reason']).to eq('too_long')
      expect(cdps.first.inputs).to be_empty
      nowhere_but_the_browser
    end

    it 'is refused on a stale frame' do
      operating do |frame|
        type_marker(frame, n: frame['n'] + 50)
        wait_until { socket.operation('refused').any? }
      end
      expect(socket.operation('refused').first['reason']).to eq('input_stale')
      expect(cdps.first.inputs).to be_empty
      nowhere_but_the_browser
    end

    it 'is refused while a tool holds the browser' do
      token = operator.reserve('chat-1')
      operating do |frame|
        type_marker(frame)
        wait_until { socket.operation('refused').any? }
      end
      operator.done('chat-1', token)
      expect(socket.operation('refused').first['reason']).to eq('busy')
      expect(cdps.first.inputs).to be_empty
      nowhere_but_the_browser
    end

    it 'is not echoed when the browser does not answer in time, or answers with an error' do
      [Monadic::WorkScreen::Cdp::Timeout, Monadic::WorkScreen::Cdp::Error, RuntimeError].each do |failure|
        socket.sent.clear
        operating do |frame|
          cdps.last.behave = lambda do |method, params|
            raise failure, "rejected #{params[:text]}" if method == 'Input.insertText'
          end
          type_marker(frame)
          wait_until { socket.operation('ended').any? }
        end
        expect(socket.operation('ended').first['reason']).to eq(failure == Monadic::WorkScreen::Cdp::Timeout ? 'timeout' : 'failed')
        nowhere_but_the_browser(cdps.last)
      end
    end

    it 'is not echoed as keys, which are only the editing keys' do
      operating do |frame|
        socket.say({ type: 'key', stream: frame['stream'], n: frame['n'], action: 'down', key: marker, modifiers: 0 })
        socket.say(mouse(frame, 'down'))
        sleep 0.2
      end
      expect(cdps.first.inputs).to be_empty
      nowhere_but_the_browser
    end

    context 'with the marker in the history of the browser' do
      let(:nav_history) do
        { 'currentIndex' => 1,
          'entries' => [{ 'id' => 10, 'url' => "https://example.com/#{marker}", 'title' => "#{marker} A" },
                        { 'id' => 11, 'url' => "https://example.com/#{marker}/b", 'title' => "#{marker} B" },
                        { 'id' => 12, 'url' => "data:text/html,#{marker}", 'title' => marker }] }
      end

      it 'sends none of its addresses or titles anywhere, whether a step is taken, refused or fails' do
        operating do |frame|
          wait_until { socket.of('history').any? }
          socket.say(history(frame, 'back'))
          wait_until { cdps.first.sent('Page.navigateToHistoryEntry').any? }
          socket.say(history(frame, 'forward'))
          wait_until { socket.operation('refused').any? }
          cdps.first.behave = lambda do |method, _|
            raise Monadic::WorkScreen::Cdp::Error, "failed at https://example.com/#{marker}" if method == 'Page.navigateToHistoryEntry'
          end
          socket.say(history(frame, 'back'))
          wait_until { socket.operation('ended').any? }
          wait_until { operator.pending_notice('chat-1')&.url }
        end
        expect(socket.operation('refused').first['reason']).to eq('history_blocked')
        expect(socket.operation('ended').first['reason']).to eq('failed')
        nowhere_but_the_browser
      end
    end

    it 'is not echoed from the page\'s cursor, whatever the page answers' do
      answers = [{ 'result' => { 'type' => 'string', 'value' => "url(https://example.com/#{marker}.png), auto" } },
                 { 'result' => { 'type' => 'string', 'value' => marker } },
                 { 'result' => { 'type' => 'object', 'value' => { 'cursor' => marker } } },
                 { 'exceptionDetails' => { 'text' => marker }, 'result' => { 'type' => 'object' } }]
      operating do |frame|
        socket.say(mouse(frame, 'down'))
        socket.say(mouse(frame, 'up'))
        answers.each_with_index do |answer, i|
          cdps.first.cursor_answer = answer
          socket.say(mouse(frame, 'move', x: 0.1 * (i + 1), buttons: 0))
          wait_until { cdps.first.sent('Runtime.evaluate').size == i + 1 }
          sleep 0.15
        end
        cdps.first.behave = ->(method, _) { raise Monadic::WorkScreen::Cdp::Error, marker if method == 'Runtime.evaluate' }
        socket.say(mouse(frame, 'move', x: 0.9, buttons: 0))
        wait_until { cdps.first.sent('Runtime.evaluate').size == answers.size + 1 }
        sleep 0.15
      end
      expect(socket.of('cursor').map { |m| m['cursor'] }.uniq).to eq(['default'])
      nowhere_but_the_browser
    end

    it 'is not echoed when the socket closes while it is sent' do
      operating do |frame|
        cdps.first.behave = ->(method, _) { sleep 0.3 if method == 'Input.insertText' }
        type_marker(frame)
      end
      nowhere_but_the_browser
    end
  end

  # code-security pin 3: turns are kept by the server.
  describe 'turns with the tools and the replies' do
    it 'sends no input while a tool acts, whatever the page sends meanwhile' do
      acting = false
      during = []
      operating do |frame|
        cdps.first.seen = ->(method, _) { during << method if acting && method.start_with?('Input.') }
        tool = Thread.new do
          20.times do
            operator.as_tool('chat-1') do
              acting = true
              sleep 0.02
              acting = false
            end
            sleep 0.01
          end
        end
        threads << tool
        60.times do |i|
          socket.say(i.even? ? mouse(frame, 'down') : mouse(frame, 'up'))
          socket.say(text(frame, 'x'))
          sleep 0.01
        end
        wait_until(5) { !tool.alive? }
      end
      expect(during).to be_empty
    end

    it 'lets go of what was held, on the same target, before a tool of the reply acts' do
      order = []
      operating do |frame|
        cdps.first.seen = ->(method, params) { order << [params[:type], params[:key]] if method.start_with?('Input.') }
        socket.say(mouse(frame, 'down'))
        socket.say(key(frame, 'down', 'ArrowLeft', modifiers: Monadic::WorkScreen::Input::SHIFT))
        wait_until { cdps.first.inputs.size == 2 }
        operator.reply_begins('chat-1', 'r1')
        tool = Thread.new { operator.as_tool('chat-1', request: 'r1') { order << :tool } }
        threads << tool
        wait_until { !tool.alive? }
        socket.say(mouse(frame, 'down'))
        wait_until { socket.operation('refused').any? }
        expect(socket.operation('refused').last['reason']).to eq('replying')
        operator.reply_ends('r1')
        socket.say(mouse(frame, 'down'))
        wait_until { socket.operation('active').size == 2 }
      end
      expect(order.first(2)).to eq([['mousePressed', nil], ['rawKeyDown', 'ArrowLeft']])
      expect(order[2, 2]).to contain_exactly(['mouseReleased', nil], ['keyUp', 'ArrowLeft'])
      expect(order[4]).to eq(:tool)
      expect(socket.operation('ended').first['reason']).to eq('replying')
      expect(cdps.first.inputs.map { |_, _, s| s }.uniq).to eq(['S-W1'])
    end
  end

  # code-security pin 4: who may operate.
  describe 'who may operate' do
    it 'takes nothing from a socket that did not open the stream it names' do
      operating(socket, subscribe: false) do
        socket.say({ type: 'mouse', stream: 1, n: 1, action: 'down', x: 0.5, y: 0.5, clicks: 1, modifiers: 0, buttons: 1 })
        wait_until { socket.operation('refused').any? }
      end
      expect(socket.operation('refused').first['reason']).to eq('not_live')
      expect(cdps).to be_empty
    end

    it "takes nothing from another chat's tab" do
      WebSocketHelper.register_live_session('tab-2', { chat_id: 'chat-2' }, 1)
      other = OperationPageSocket.new
      operating do |frame|
        Async do
          stream_for(other).run
        end
        other.say(type: 'auth', token: Monadic::WorkScreen::Tokens.issue('tab-2', 1))
        other.say(type: 'subscribe', browser: 1)
        other.say(mouse(frame, 'down'))
        wait_until { other.operation('refused').any? }
        other.hang_up
      end
      expect(other.of('state').first).to include('state' => 'waiting', 'reason' => 'no_browser')
      expect(cdps.size).to eq(1)
      expect(cdps.first.inputs).to be_empty
    ensure
      WebSocketHelper.unregister_live_session('tab-2', 1)
    end

    it 'gives one tab of the chat the operation at a time' do
      session2 = { chat_id: 'chat-1' }
      WebSocketHelper.register_live_session('tab-3', session2, 1)
      other = OperationPageSocket.new
      operating do |frame|
        socket.say(mouse(frame, 'down'))
        wait_until { cdps.first.inputs.any? }
        Async { stream_for(other).run }
        other.say(type: 'auth', token: Monadic::WorkScreen::Tokens.issue('tab-3', 1))
        other.say(type: 'subscribe', browser: 1)
        wait_until { other.of('frame').any? }
        theirs = other.of('frame').first
        other.say(mouse(theirs, 'down'))
        wait_until { other.operation('refused').any? }
        other.hang_up
      end
      expect(other.operation('refused').first['reason']).to eq('taken')
      expect(cdps.last.inputs).to be_empty
    ensure
      WebSocketHelper.unregister_live_session('tab-3', 1)
    end

    it 'stops taking input once the tab is in another chat' do
      operating do |frame|
        socket.say(mouse(frame, 'down'))
        wait_until { cdps.first.inputs.any? }
        session[:chat_id] = 'chat-other'
        socket.say(mouse(frame, 'up'))
        wait_until { socket.of('state').last['state'] == 'ended' }
      end
      expect(cdps.first.inputs.map { |_, p| p[:type] }).to eq(%w[mousePressed mouseReleased])
      expect(socket.operation('ended').first['reason']).to eq('stopped')
    end

    it 'takes nothing in development, where there is no work screen' do
      allow(Monadic::WorkScreen).to receive(:available?).and_return(false)
      operating(socket, subscribe: false) do
        socket.say(type: 'subscribe', browser: 1)
        wait_until { socket.of('state').any? }
        socket.say({ type: 'text', stream: 1, n: 1, text: 'a' })
        wait_until { socket.operation('refused').any? }
      end
      expect(socket.operation('refused').first['reason']).to eq('not_live')
      expect(cdps).to be_empty
    end
  end

  # code-security pin 6: where the user can take the browser.
  describe 'where the browser may go' do
    it 'denies downloads, does not open a file chooser, and lets only http(s) pages load' do
      operating do |_|
        cdp = cdps.first
        %w[https://example.com/ http://example.com/a file:///etc/passwd chrome://settings devtools://devtools/x
           view-source:https://example.com/ data:text/html,x javascript:alert(1)].each_with_index do |url, i|
          cdp.event('method' => 'Fetch.requestPaused', 'sessionId' => 'S-W1',
                    'params' => { 'requestId' => "R#{i}", 'request' => { 'url' => url }, 'resourceType' => 'Document' })
        end
        cdp.event('method' => 'Page.fileChooserOpened', 'sessionId' => 'S-W1', 'params' => { 'mode' => 'selectSingle' })
        cdp.event('method' => 'Browser.downloadWillBegin', 'params' => { 'url' => 'https://example.com/f.zip' })
        wait_until { socket.of('notice').size == 2 }
      end
      cdp = cdps.first
      expect(cdp.sent('Browser.setDownloadBehavior').first[1]).to eq(behavior: 'deny', eventsEnabled: true)
      expect(cdp.sent('Browser.setDownloadBehavior').first[2]).to be_nil
      expect(cdp.sent('Page.setInterceptFileChooserDialog').first[1]).to include(enabled: true)
      expect(cdp.sent('Fetch.enable').first[1][:patterns]).to eq([{ urlPattern: '*', resourceType: 'Document',
                                                                     requestStage: 'Request' }])
      continued = cdp.notices.select { |m, _| m == 'Fetch.continueRequest' }.map { |_, p| p[:requestId] }
      failed = cdp.notices.select { |m, _| m == 'Fetch.failRequest' }.map { |_, p| [p[:requestId], p[:errorReason]] }
      expect(continued).to eq(%w[R0 R1])
      expect(failed).to eq((2..7).map { |i| ["R#{i}", 'BlockedByClient'] })
      expect(socket.of('notice').map { |m| m['reason'] }).to contain_exactly('file_chooser', 'download_denied')
      expect(cdp.commands.map(&:first)).not_to include('DOM.setFileInputFiles')
    end

    it 'takes the page back to blank when its main frame comes to a page it may not show' do
      operating do |frame|
        socket.say(mouse(frame, 'down'))
        wait_until { cdps.first.inputs.any? }
        cdps.first.event('method' => 'Page.frameNavigated', 'sessionId' => 'S-W1',
                         'params' => { 'frame' => { 'id' => 'C', 'parentId' => 'F', 'url' => 'data:text/html,x' } })
        cdps.first.event('method' => 'Page.frameNavigated', 'sessionId' => 'S-W1',
                         'params' => { 'frame' => { 'id' => 'F', 'url' => 'file:///etc/hosts' } })
        wait_until { socket.operation('ended').any? }
      end
      expect(cdps.first.notices.select { |m, _| m == 'Page.navigate' }).to eq([['Page.navigate', { url: 'about:blank' }, 'S-W1']])
      expect(socket.operation('ended').first['reason']).to eq('blocked')
      expect(cdps.first.inputs.last[1][:type]).to eq('mouseReleased')
    end

    it 'shows the browser without operating it when the safeguards are not taken' do
      operating(socket, subscribe: false) do
        allow_any_instance_of(OperationCdp).to receive(:behave).and_return(lambda do |method, _|
          raise Monadic::WorkScreen::Cdp::Error, 'no' if method == 'Fetch.enable'
        end)
        socket.say(type: 'subscribe', browser: 1)
        wait_until { socket.of('frame').any? }
        frame = socket.of('frame').first
        socket.say(mouse(frame, 'down'))
        wait_until { socket.operation('refused').any? }
      end
      expect(socket.operation('refused').first['reason']).to eq('unavailable')
      expect(cdps.first.inputs).to be_empty
    end
  end

  describe 'JavaScript dialogs' do
    def open_dialog(cdp, type = 'confirm', message = "Leave?\nReally")
      cdp.event('method' => 'Page.javascriptDialogOpening', 'sessionId' => 'S-W1',
                'params' => { 'type' => type, 'message' => message, 'url' => 'https://example.com/' })
      wait_until { socket.of('dialog').any? }
    end

    it 'shows the dialog on the page only, takes no input while it is open, and closes it on Cancel' do
      operating do |frame|
        open_dialog(cdps.first)
        socket.say(mouse(frame, 'down'))
        wait_until { socket.operation('refused').any? }
        socket.say(type: 'dialog-answer', stream: frame['stream'], id: socket.of('dialog').first['id'], accept: false,
                   text: 'ignored')
        wait_until { socket.of('dialog').size == 2 }
      end
      expect(socket.of('dialog').first).to include('state' => 'open', 'kind' => 'confirm', 'text' => 'Leave? Really',
                                                   'origin' => 'example.com')
      expect(socket.operation('refused').first['reason']).to eq('dialog')
      expect(cdps.first.sent('Page.handleJavaScriptDialog').map { |c| c[1] }).to eq([{ accept: false }])
      expect(cdps.first.inputs).to be_empty
    end

    it 'keeps the operation and the dialog while the input that opened it waits for the answer' do
      operating do |frame|
        cdp = cdps.first
        cdp.behave = lambda do |method, params|
          next unless method == 'Input.dispatchMouseEvent' && params[:type] == 'mouseReleased'

          cdp.event('method' => 'Page.javascriptDialogOpening', 'sessionId' => 'S-W1',
                    'params' => { 'type' => 'confirm', 'message' => 'Sure?', 'url' => 'https://example.com/' })
          wait_until { socket.of('dialog').any? }
          raise Monadic::WorkScreen::Cdp::Timeout, 'no answer while the dialog is open'
        end
        socket.say(mouse(frame, 'down'))
        socket.say(mouse(frame, 'up'))
        wait_until { cdp.sent('Input.dispatchMouseEvent').size >= 2 && socket.of('dialog').any? }
        sleep 0.1
        socket.say(type: 'dialog-answer', stream: frame['stream'], id: socket.of('dialog').first['id'], accept: true,
                   text: '')
        wait_until { socket.of('dialog').size == 2 }
        expect(socket.operation('ended')).to be_empty
      end
      expect(cdps.first.sent('Page.handleJavaScriptDialog').map { |c| c[1] }).to eq([{ accept: true }])
    end

    it 'ends the operation on an input with no answer when no dialog is open' do
      operating do |frame|
        cdps.first.behave = lambda do |method, params|
          raise Monadic::WorkScreen::Cdp::Timeout, 'no answer' if method == 'Input.dispatchMouseEvent' &&
                                                                   params[:type] == 'mouseReleased'
        end
        socket.say(mouse(frame, 'down'))
        socket.say(mouse(frame, 'up'))
        wait_until { socket.operation('ended').any? }
      end
      expect(socket.operation('ended').first['reason']).to eq('timeout')
    end

    # What the browser was told when the user answered a dialog of type.
    def answer(type, accept, text)
      socket.sent.clear
      operating do |frame|
        open_dialog(cdps.last, type)
        socket.say(type: 'dialog-answer', stream: frame['stream'], id: socket.of('dialog').first['id'], accept: accept,
                   text: text)
        wait_until { socket.of('dialog').size == 2 }
      end
      cdps.last.sent('Page.handleJavaScriptDialog').map { |c| c[1] }
    end

    it 'answers OK, with the text typed only for a prompt' do
      expect(answer('confirm', true, 'not for a confirm')).to eq([{ accept: true }])
      expect(answer('prompt', true, 'Ada')).to eq([{ accept: true, promptText: 'Ada' }])
      expect(answer('beforeunload', true, '')).to eq([{ accept: true }])
    end

    it 'sends no text with a cancelled prompt' do
      expect(answer('prompt', false, 'Ada')).to eq([{ accept: false }])
    end

    {
      'for another stream' => ->(stream, id) { { stream: stream + 1, id: id, accept: true, text: '' } },
      'for another dialog' => ->(stream, id) { { stream: stream, id: id + 1, accept: true, text: '' } },
      'that is not true or false' => ->(stream, id) { { stream: stream, id: id, accept: 'yes', text: '' } },
      'whose text is not text' => ->(stream, id) { { stream: stream, id: id, accept: true, text: 1 } },
      'with too long a text' => lambda { |stream, id|
        { stream: stream, id: id, accept: true, text: 'a' * (Monadic::WorkScreen::Input::TEXT_CHARS + 1) }
      }
    }.each do |what, fields|
      it "takes no answer #{what}" do
        operating do |frame|
          open_dialog(cdps.first, 'prompt')
          socket.say(type: 'dialog-answer', **fields.call(frame['stream'], socket.of('dialog').first['id']))
        end
        expect(cdps.first.sent('Page.handleJavaScriptDialog').map { |c| c[1] }).to eq([{ accept: false }])
      end
    end

    it 'gives an answer to the dialog it names, never to one opened after it' do
      stub_const('Monadic::WorkScreen::Stream::DIALOG_LIMIT', 0.3)
      operating do |frame|
        open_dialog(cdps.first, 'prompt')
        first = socket.of('dialog').first['id']
        wait_until { socket.of('dialog').last['state'] == 'closed' }
        cdps.first.event('method' => 'Page.javascriptDialogOpening', 'sessionId' => 'S-W1',
                         'params' => { 'type' => 'prompt', 'message' => 'Next', 'url' => 'https://other.example/' })
        wait_until { socket.of('dialog').size == 3 }
        socket.say(type: 'dialog-answer', stream: frame['stream'], id: first, accept: true, text: 'meant for the first')
        wait_until { socket.of('dialog').size == 4 }
      end
      opened = socket.of('dialog').select { |m| m['state'] == 'open' }
      expect(opened.map { |m| m['origin'] }).to eq(['example.com', 'other.example'])
      expect(opened.map { |m| m['id'] }.uniq.size).to eq(2)
      expect(cdps.first.sent('Page.handleJavaScriptDialog').map { |c| c[1] }).to eq([{ accept: false }] * 2)
    end

    it 'closes a dialog after its time, when a reply begins, and when the stream stops' do
      stub_const('Monadic::WorkScreen::Stream::DIALOG_LIMIT', 0.3)
      operating do |_|
        open_dialog(cdps.first, 'alert')
        wait_until { socket.of('dialog').last['state'] == 'closed' }
      end
      expect(cdps.first.sent('Page.handleJavaScriptDialog').map { |c| c[1] }).to eq([{ accept: true }])

      stub_const('Monadic::WorkScreen::Stream::DIALOG_LIMIT', 30)
      socket.sent.clear
      operating do |_|
        open_dialog(cdps.last, 'prompt')
        operator.reply_begins('chat-1', 'r1')
        wait_until { socket.of('dialog').last['state'] == 'closed' }
        operator.reply_ends('r1')
      end
      expect(cdps.last.sent('Page.handleJavaScriptDialog').size).to eq(1)

      socket.sent.clear
      operating { |_| open_dialog(cdps.last, 'beforeunload') }
      expect(cdps.last.sent('Page.handleJavaScriptDialog').map { |c| c[1] }).to eq([{ accept: false }])
    end

    it 'tells the page of a new window and goes on with the page shown' do
      operating do |frame|
        cdps.first.event('method' => 'Page.windowOpen', 'sessionId' => 'S-W1',
                         'params' => { 'url' => 'https://example.com/popup' })
        wait_until { socket.of('notice').any? }
        socket.say(mouse(frame, 'down'))
        wait_until { cdps.first.inputs.any? }
      end
      expect(socket.of('notice').first['reason']).to eq('new_window')
      expect(cdps.first.inputs.first[2]).to eq('S-W1')
    end
  end

  # Back and Forward: the server picks the entry; only the two Page methods.
  describe 'Back and Forward' do
    let(:nav_history) do
      { 'currentIndex' => 1,
        'entries' => [{ 'id' => 10, 'url' => 'https://example.com/a', 'title' => 'A' },
                      { 'id' => 11, 'url' => 'https://example.com/b', 'title' => 'B' },
                      { 'id' => 12, 'url' => 'https://example.com/c', 'title' => 'C' }] }
    end
    let(:history_mod) { Monadic::WorkScreen::History }

    def went(cdp = cdps.first) = cdp.sent('Page.navigateToHistoryEntry').map { |_, p, s| [p, s] }

    it 'goes one entry back or forward as the browser lists them, counted as the user operating it' do
      operating do |frame|
        socket.say(history(frame, 'back'))
        wait_until { went.size == 1 }
        expect(socket.operation('active').size).to eq(1)
        socket.say(history(frame, 'forward'))
        wait_until { went.size == 2 }
        wait_until { operator.pending_notice('chat-1')&.url }
      end
      expect(went).to eq([[{ entryId: 10 }, 'S-W1'], [{ entryId: 12 }, 'S-W1']])
      sent = cdps.first.commands.map(&:first) - %w[Target.attachToTarget Page.enable Fetch.enable
                                                   Page.setInterceptFileChooserDialog Browser.setDownloadBehavior
                                                   Page.getLayoutMetrics Page.captureScreenshot Page.startScreencast
                                                   Target.getTargetInfo]
      expect(sent.uniq).to contain_exactly(*history_mod::METHODS)
      notice = operator.pending_notice('chat-1')
      expect(notice.count).to eq(2)
      expect(Monadic::Workbench::Observation.operated_browser(notice))
        .to eq('url' => 'https://example.com/form', 'title' => 'Form')
    end

    it 'tells the page only whether a step either way may be taken' do
      operating do |_|
        wait_until { socket.of('history').any? }
        cdps.first.history = { 'currentIndex' => 0, 'entries' => nav_history['entries'] }
        cdps.first.event('method' => 'Page.frameNavigated', 'sessionId' => 'S-W1',
                         'params' => { 'frame' => { 'id' => 'W1', 'url' => 'https://example.com/a' } })
        wait_until { socket.of('history').size == 2 }
      end
      expect(socket.of('history').map(&:keys)).to all(contain_exactly('type', 'stream', 'back', 'forward'))
      expect(socket.of('history').map { |m| [m['back'], m['forward']] }).to eq([[true, true], [false, true]])
    end

    it 'takes the entry from the browser only: a page naming an entry, an index, an address or another direction is refused' do
      probes = []
      operating do |frame|
        probes = [history(frame, 'back').merge(entryId: 12), history(frame, 'back').merge(index: 0),
                  history(frame, 'back').merge(url: 'https://example.com/x'), history(frame, 'up'),
                  history(frame, 'Back'), history(frame, -1), history(frame, 'back').except(:n),
                  { type: 'history', stream: frame['stream'], n: frame['n'], direction: 'back', method: 'Page.navigate' }]
      end
      probes.each do |probe|
        page = OperationPageSocket.new
        operating(page) do |frame|
          page.say(probe)
          page.say(history(frame, 'back'))
          sleep 0.2
        end
        expect(page.of('operation')).to be_empty
        expect(went(cdps.last)).to be_empty
      end
    end

    it 'tells the page a step is possible only toward a web page' do
      operating do |_|
        wait_until { socket.of('history').any? }
        blocked = nav_history['entries'].map.with_index do |entry, i|
          i == 1 ? entry : entry.merge('url' => i.zero? ? 'about:blank' : 'data:text/html,x')
        end
        cdps.first.history = { 'currentIndex' => 1, 'entries' => blocked }
        cdps.first.event('method' => 'Page.navigatedWithinDocument', 'sessionId' => 'S-W1',
                         'params' => { 'frameId' => 'W1', 'url' => 'https://example.com/b#x' })
        wait_until { socket.of('history').size == 2 }
      end
      expect(socket.of('history').map { |m| [m['back'], m['forward']] }).to eq([[true, true], [false, false]])
      expect(history_mod.state(cdps.first, 'S-W1')).to eq(back: false, forward: false)
    end

    it 'is refused at either end of the history, with nothing sent' do
      operating do |frame|
        cdps.first.history = { 'currentIndex' => 0, 'entries' => nav_history['entries'].first(1) }
        socket.say(history(frame, 'back'))
        wait_until { socket.operation('refused').any? }
        socket.say(history(frame, 'forward'))
        wait_until { socket.operation('refused').size == 2 }
      end
      expect(socket.operation('refused').map { |m| m['reason'] }).to eq(%w[history_end history_end])
      expect(went).to be_empty
      # Only the stream stopping ends it.
      expect(socket.operation('ended').map { |m| m['reason'] }).to eq(['stopped'])
    end

    it 'does not go to an entry that is not a web page' do
      %w[about:blank chrome-error://chromewebdata/ data:text/html,x file:///etc/hosts].each do |url|
        socket.sent.clear
        operating do |frame|
          cdps.last.history = { 'currentIndex' => 1,
                                'entries' => [{ 'id' => 10, 'url' => url, 'title' => '' }, nav_history['entries'][1]] }
          socket.say(history(frame, 'back'))
          wait_until { socket.operation('refused').any? }
        end
        expect(socket.operation('refused').first['reason']).to eq('history_blocked')
        expect(went(cdps.last)).to be_empty
        expect(history_mod.state(cdps.last, 'S-W1')).to eq(back: false, forward: false)
      end
    end

    it 'is refused while a tool holds the browser or a reply runs' do
      token = operator.reserve('chat-1')
      operating do |frame|
        socket.say(history(frame, 'back'))
        wait_until { socket.operation('refused').any? }
        operator.done('chat-1', token)
        operator.reply_begins('chat-1', 'r1')
        socket.say(history(frame, 'forward'))
        wait_until { socket.operation('refused').size == 2 }
        operator.reply_ends('r1')
      end
      expect(socket.operation('refused').map { |m| m['reason'] }).to eq(%w[busy replying])
      expect(went).to be_empty
    end

    it 'is refused on a frame no longer shown, and in development' do
      operating do |frame|
        socket.say(history(frame, 'back', n: frame['n'] + 50))
        wait_until { socket.operation('refused').any? }
      end
      expect(socket.operation('refused').first['reason']).to eq('input_stale')
      socket.sent.clear
      allow(Monadic::WorkScreen).to receive(:available?).and_return(false)
      operating(socket, subscribe: false) do
        socket.say(type: 'subscribe', browser: 1)
        wait_until { socket.of('state').any? }
        socket.say({ type: 'history', stream: 1, n: 1, direction: 'back' })
        wait_until { socket.operation('refused').any? }
      end
      expect(socket.operation('refused').first['reason']).to eq('not_live')
      expect(cdps.flat_map { |c| went(c) }).to be_empty
    end

    it 'ends the operation with a fixed reason when the browser fails, never its words' do
      [Monadic::WorkScreen::Cdp::Timeout, Monadic::WorkScreen::Cdp::Error, RuntimeError].each do |failure|
        socket.sent.clear
        operating do |frame|
          cdps.last.behave = ->(method, _) { raise failure, 'browser words' if method == 'Page.navigateToHistoryEntry' }
          socket.say(history(frame, 'back'))
          wait_until { socket.operation('ended').any? }
        end
        expect(socket.operation('ended').first['reason']).to eq(failure == Monadic::WorkScreen::Cdp::Timeout ? 'timeout' : 'failed')
        expect(JSON.generate(socket.sent)).not_to include('browser words')
      end
    end

    it 'sends only the two Page methods, with only the entry id, whatever is asked of it' do
      expect(history_mod::METHODS).to eq(%w[Page.getNavigationHistory Page.navigateToHistoryEntry])
      expect(history_mod::METHODS & Monadic::WorkScreen::Input::METHODS).to be_empty
      probes = [['Page.navigate', { url: 'https://example.com/' }], ['Page.reload', {}],
                ['Page.navigateToHistoryEntry', { entryId: 1, url: 'https://example.com/' }],
                ['Page.navigateToHistoryEntry', { entryId: '1' }], ['Page.navigateToHistoryEntry', {}],
                ['Page.getNavigationHistory', { entryId: 1 }], ['Runtime.evaluate', { expression: '1' }]]
      cdp = OperationCdp.new
      probes.each do |method, params|
        expect { history_mod.command(cdp, 'S-W1', method, params) }.to raise_error(history_mod::Refused)
      end
      expect(cdp.commands).to be_empty
      expect(history_mod.checked!('Page.navigateToHistoryEntry', { entryId: 3 })).to be(true)
    end
  end

  describe 'loading' do
    it 'tells the page when the main frame starts and stops loading, and of no other frame' do
      operating do |_|
        cdp = cdps.first
        [['Page.frameStartedLoading', 'C'], ['Page.frameStartedLoading', 'W1'], ['Page.frameStartedLoading', 'W1'],
         ['Page.frameStoppedLoading', 'C'], ['Page.frameStoppedLoading', 'W1']].each do |method, id|
          cdp.event('method' => method, 'sessionId' => 'S-W1', 'params' => { 'frameId' => id })
        end
        cdp.event('method' => 'Page.frameStartedLoading', 'sessionId' => 'S-OTHER', 'params' => { 'frameId' => 'W1' })
        wait_until { socket.of('loading').size == 2 }
        sleep 0.2
      end
      expect(socket.of('loading').map(&:keys)).to all(contain_exactly('type', 'stream', 'loading'))
      expect(socket.of('loading').map { |m| m['loading'] }).to eq([true, false])
    end

    it 'follows the main frame a navigation names' do
      operating do |_|
        cdp = cdps.first
        cdp.event('method' => 'Page.frameNavigated', 'sessionId' => 'S-W1',
                  'params' => { 'frame' => { 'id' => 'M2', 'url' => 'https://example.com/' } })
        cdp.event('method' => 'Page.frameStartedLoading', 'sessionId' => 'S-W1', 'params' => { 'frameId' => 'W1' })
        cdp.event('method' => 'Page.frameStartedLoading', 'sessionId' => 'S-W1', 'params' => { 'frameId' => 'M2' })
        wait_until { socket.of('loading').any? }
        sleep 0.2
      end
      expect(socket.of('loading').map { |m| m['loading'] }).to eq([true])
    end
  end

  # The page keeps its socket a while after the browser goes out of sight;
  # the operation ends at once.
  describe 'a socket kept while out of sight' do
    let(:nav_history) do
      { 'currentIndex' => 1,
        'entries' => [{ 'id' => 10, 'url' => 'https://example.com/a', 'title' => 'A' },
                      { 'id' => 11, 'url' => 'https://example.com/b', 'title' => 'B' },
                      { 'id' => 12, 'url' => 'https://example.com/c', 'title' => 'C' }] }
    end

    it 'holds no operation once the page ends it: the claim is free at once, and a new one starts only on a drawn frame' do
      operating do |frame|
        socket.say(history(frame, 'back'))
        wait_until { cdps.first.sent('Page.navigateToHistoryEntry').any? }
        socket.say(type: 'operation-end', stream: frame['stream'])
        wait_until { socket.operation('ended').any? }
        other = Object.new
        op = operator.claim('chat-1', 1, other)
        expect(op).to be_a(Integer)
        operator.ending('chat-1', op)
        operator.released('chat-1', op, ok: true)
        socket.say(history(frame, 'back', n: frame['n'] + 50))
        socket.say(text(frame, 'x', n: frame['n'] + 50))
        wait_until { socket.operation('refused').any? }
        expect(socket.operation('refused').map { |m| m['reason'] }.uniq).to eq(['input_stale'])
        socket.say(history(frame, 'forward'))
        wait_until { socket.operation('active').size == 2 }
      end
      expect(cdps.first.inputs).to be_empty
    end

    it 'releases the stream when the socket closes' do
      operating do |frame|
        socket.say(history(frame, 'back'))
        wait_until { cdps.first.sent('Page.navigateToHistoryEntry').any? }
      end
      expect(cdps.first.closed?).to be(true)
      expect(cdps.first.notices.map(&:first)).to include('Page.stopScreencast')
      expect(operator.claim('chat-1', 1, Object.new)).to be_a(Integer)
    end
  end

  describe 'the address the page shows' do
    let(:noted) { [] }

    before do
      board = double('board')
      allow(board).to receive(:note_href) { |instance, href| noted << [instance, href] }
      allow(Monadic::Workbench::Board).to receive(:existing).with('chat-1').and_return(board)
    end

    it 'tells the page its main frame\'s address, without user information, and keeps it on the board' do
      operating do |_|
        wait_until { socket.of('address').any? }
        cdps.first.event('method' => 'Page.frameNavigated', 'sessionId' => 'S-W1',
                         'params' => { 'frame' => { 'id' => 'W1', 'url' => 'https://user:pw@example.com/b?x=1#y' } })
        cdps.first.event('method' => 'Page.frameNavigated', 'sessionId' => 'S-W1',
                         'params' => { 'frame' => { 'id' => 'C', 'parentId' => 'W1', 'url' => 'https://ads.example.com/' } })
        cdps.first.event('method' => 'Page.frameNavigated', 'sessionId' => 'S-W1',
                         'params' => { 'frame' => { 'id' => 'W1', 'url' => 'file:///etc/hosts' } })
        wait_until { socket.of('address').size == 3 }
        sleep 0.2
      end
      expect(socket.of('address').map(&:keys)).to all(contain_exactly('type', 'stream', 'url'))
      expect(socket.of('address').map { |m| m['url'] })
        .to eq(['https://example.com/form?q=1', 'https://example.com/b?x=1#y', ''])
      wait_until { noted.size == 2 }
      expect(noted).to contain_exactly([1, 'https://example.com/form?q=1'], [1, 'https://example.com/b?x=1#y'])
      expect(JSON.generate(socket.sent)).not_to include('pw@')
      known = %w[state frame operation dialog notice history loading scroll cursor address]
      expect(socket.sent.map { |m| m['type'] }.uniq - known).to be_empty
    end
  end

  describe 'where the page is scrolled' do
    it 'tells the page three numbers, read now and then, again only when they change' do
      stub_const('Monadic::WorkScreen::Stream::SCROLL_CHECK', 0.3)
      operating do |_|
        cdp = cdps.first
        cdp.page_height = 3000
        wait_until { socket.of('scroll').any? }
        sleep 0.8
        expect(socket.of('scroll').size).to eq(1)
        cdp.page_top = 1200.04
        cdp.frame('NEXT', { 'deviceWidth' => 800, 'deviceHeight' => 400, 'offsetTop' => 0, 'pageScaleFactor' => 1,
                            'scrollOffsetY' => 1200 })
        wait_until { socket.of('scroll').size == 2 }
      end
      expect(socket.of('scroll').map(&:keys)).to all(contain_exactly('type', 'stream', 'top', 'height', 'view'))
      expect(socket.of('scroll').map { |m| m.values_at('top', 'height', 'view') }).to eq([[0, 3000, 500], [1200.0, 3000, 500]])
      expect(JSON.generate(socket.of('scroll'))).not_to include('example.com')
    end

    it 'reads again soon after a frame shows the page scrolled, not on every frame' do
      stub_const('Monadic::WorkScreen::Stream::SCROLL_CHECK', 60)
      operating do |_|
        cdp = cdps.first
        cdp.page_height = 3000
        cdp.page_top = 100
        reads = -> { cdp.sent('Page.getLayoutMetrics').size }
        before = reads.call
        metadata = { 'deviceWidth' => 800, 'deviceHeight' => 400, 'offsetTop' => 0, 'pageScaleFactor' => 1,
                     'scrollOffsetY' => 100 }
        next_frame(cdp, socket, metadata)
        wait_until { socket.of('scroll').any? }
        after = reads.call
        3.times { next_frame(cdp, socket, metadata) }
        sleep 0.4
        expect(reads.call).to eq(after)
        expect(after - before).to eq(1)
      end
      expect(socket.of('scroll').first.values_at('top', 'height', 'view')).to eq([100, 3000, 500])
    end

    it 'says nothing when the browser does not say the page\'s height, or is not operated' do
      operating do |_|
        sleep 0.4
      end
      expect(socket.of('scroll')).to be_empty
      operator.enabled = false
      socket.sent.clear
      operating do |_|
        cdps.last.page_height = 3000
        sleep 0.4
      end
      expect(socket.of('scroll')).to be_empty
    end
  end

  # The pointer's shape, read by the server alone while the user operates.
  describe 'hovering and the pointer\'s shape' do
    let(:cursor) { Monadic::WorkScreen::Cursor }

    def hover(frame, x: 0.5, y: 0.5) = mouse(frame, 'move', x: x, y: y, buttons: 0)
    def evaluations(cdp = cdps.first) = cdp.sent('Runtime.evaluate')

    it 'keeps the function read verbatim' do
      expect(cursor::FUNCTION).to eq(
        "(function (x, y) { var el = document.elementFromPoint(x, y); if (!el) return 'default'; " \
        "var cursor = getComputedStyle(el).cursor; if (cursor !== 'auto') return cursor; " \
        "if (el.closest('a[href], area[href]')) return 'pointer'; " \
        "if (el.closest('textarea, [contenteditable=\"\"], [contenteditable=\"true\"]')) return 'text'; " \
        "var field = el.closest('input'); " \
        "if (field && /^(text|search|email|url|tel|password|number)$/.test(field.type)) return 'text'; " \
        "return 'default'; })"
      )
      expect(cursor::FUNCTION).to be_frozen
      expect(cursor::METHODS).to eq(%w[Page.createIsolatedWorld Runtime.evaluate])
      expect(cursor::METHODS & (Monadic::WorkScreen::Input::METHODS + Monadic::WorkScreen::History::METHODS)).to be_empty
      expect(cursor::KEYWORDS).to eq(%w[default pointer text move grab grabbing not-allowed crosshair col-resize
                                        row-resize ew-resize ns-resize wait progress help])
    end

    it 'writes only finite numbers within the viewport into the expression' do
      expect(cursor.expression(12.34, 900, 800, 600)).to eq("#{cursor::FUNCTION}(12.3, 600.0)")
      expect(cursor.expression(-5, 3, 800, 600)).to eq("#{cursor::FUNCTION}(0.0, 3.0)")
      ['1); alert(1', '1', nil, Float::NAN, Float::INFINITY, -Float::INFINITY, [1], { x: 1 }].each do |bad|
        expect { cursor.expression(bad, 1, 800, 600) }.to raise_error(cursor::Refused)
        expect { cursor.expression(1, bad, 800, 600) }.to raise_error(cursor::Refused)
      end
      expect { cursor.expression(1, 1, Float::INFINITY, 600) }.to raise_error(cursor::Refused)
      expect { cursor.expression(1, 1, 0, 600) }.to raise_error(cursor::Refused)
    end

    it 'sends only its two methods, each with only its own parameters, and the function with two numbers' do
      good = { expression: "#{cursor::FUNCTION}(1.0, 2.0)", contextId: 3, returnByValue: true, awaitPromise: false,
               silent: true, timeout: 200 }
      expect(cursor.checked!('Runtime.evaluate', good)).to be(true)
      probes = [['Runtime.evaluate', good.merge(expression: 'document.cookie')],
                ['Runtime.evaluate', good.merge(expression: "#{cursor::FUNCTION}(1.0, 2.0); fetch('x')")],
                ['Runtime.evaluate', good.merge(expression: "#{cursor::FUNCTION}(NaN, 2.0)")],
                ['Runtime.evaluate', good.merge(expression: "#{cursor::FUNCTION}('a', 2.0)")],
                ['Runtime.evaluate', good.merge(includeCommandLineAPI: true)],
                ['Runtime.evaluate', good.reject { |k, _| k == :contextId }],
                ['Runtime.evaluate', good.merge(contextId: '3')],
                ['Runtime.callFunctionOn', { functionDeclaration: cursor::FUNCTION }],
                ['Page.navigate', { url: 'https://example.com/' }],
                ['Page.createIsolatedWorld', { frameId: 'F', worldName: 'x', grantUniveralAccess: true, extra: 1 }]]
      cdp = OperationCdp.new
      probes.each do |method, params|
        expect { cursor.command(cdp, 'S-W1', method, params) }.to raise_error(cursor::Refused)
      end
      expect(cdp.commands).to be_empty
      expect { Monadic::WorkScreen::Input.checked!('Runtime.evaluate', { expression: '1' }) }
        .to raise_error(Monadic::WorkScreen::Input::Refused)
    end

    it 'takes no answer longer than RESULT_CHARS, whatever the keywords are' do
      long = 'x' * (cursor::RESULT_CHARS + 1)
      stub_const('Monadic::WorkScreen::Cursor::KEYWORDS', cursor::KEYWORDS + [long])
      expect(cursor.keyword({ 'result' => { 'value' => long } })).to eq('default')
      expect(cursor.keyword({ 'result' => { 'value' => 'pointer' } })).to eq('pointer')
    end

    it 'takes a String of a known shape only; anything else, or a failure, is the default' do
      expect(cursor.keyword({ 'result' => { 'value' => 'pointer' } })).to eq('pointer')
      [{ 'result' => { 'value' => { 'a' => 1 } } }, { 'result' => { 'value' => 'x' * 65 } },
       { 'result' => { 'value' => 'zoom-in' } }, { 'result' => { 'value' => 'url(a.png), pointer' } },
       { 'exceptionDetails' => {}, 'result' => { 'value' => 'pointer' } }, nil, 'pointer'].each do |answer|
        expect(cursor.keyword(answer)).to eq('default')
      end
    end

    it 'sends a hover as a move with no button, reads the shape in a world of its own, and tells the page when it changes' do
      operating do |frame|
        socket.say(mouse(frame, 'down'))
        socket.say(mouse(frame, 'up'))
        socket.say(hover(frame, x: 0.25, y: 0.5))
        wait_until { socket.of('cursor').any? }
        sleep 0.15
        socket.say(hover(frame, x: 0.3, y: 0.5))
        wait_until { evaluations.size == 2 }
        sleep 0.15
        cdps.first.cursor_answer = { 'result' => { 'type' => 'string', 'value' => 'text' } }
        socket.say(hover(frame, x: 0.35, y: 0.5))
        wait_until { socket.of('cursor').size == 2 }
      end
      cdp = cdps.first
      moves = cdp.inputs.select { |_, p| p[:type] == 'mouseMoved' }
      expect(moves.map { |_, p| p[:buttons] }.uniq).to eq([0])
      world = cdp.sent('Page.createIsolatedWorld')
      expect(world.size).to eq(1)
      expect(world.first[1]).to eq(frameId: 'W1', worldName: cursor::WORLD_NAME, grantUniveralAccess: false)
      evaluations.each do |_, params, session|
        expect(session).to eq('S-W1')
        expect(params.keys).to contain_exactly(:expression, :contextId, :returnByValue, :awaitPromise, :silent, :timeout)
        expect(params).to include(contextId: 41, returnByValue: true, awaitPromise: false, silent: true)
      end
      # The first still shows a viewport of 1000 x 500 CSS pixels.
      expect(evaluations.first[1][:expression]).to eq("#{cursor::FUNCTION}(250.0, 250.0)")
      expect(socket.of('cursor').map(&:keys)).to all(contain_exactly('type', 'stream', 'cursor'))
      expect(socket.of('cursor').map { |m| m['cursor'] }).to eq(%w[pointer text])
    end

    it 'makes its world again after the page changed' do
      operating do |frame|
        socket.say(mouse(frame, 'down'))
        socket.say(mouse(frame, 'up'))
        socket.say(hover(frame))
        wait_until { evaluations.size == 1 }
        cdps.first.event('method' => 'Page.frameNavigated', 'sessionId' => 'S-W1',
                         'params' => { 'frame' => { 'id' => 'W1', 'url' => 'https://example.com/next' } })
        sleep 0.2
        fresh = next_frame(cdps.first)
        socket.say(mouse(fresh, 'down'))
        socket.say(mouse(fresh, 'up'))
        socket.say(hover(fresh))
        wait_until { evaluations.size == 2 }
      end
      expect(cdps.first.sent('Page.createIsolatedWorld').size).to eq(2)
    end

    it 'reads at most once each while, the newest place' do
      stub_const('Monadic::WorkScreen::Stream::CURSOR_GAP', 0.4)
      operating do |frame|
        socket.say(mouse(frame, 'down'))
        socket.say(mouse(frame, 'up'))
        10.times { |i| socket.say(hover(frame, x: 0.05 * (i + 1))) }
        wait_until { evaluations.any? && evaluations.last[1][:expression].include?('(500.0, 250.0)') }
        count = evaluations.size
        expect(count).to be <= 2
        socket.say(hover(frame, x: 0.1))
        sleep 0.15
        expect(evaluations.size).to eq(count)
        wait_until { evaluations.size == count + 1 }
      end
      expect(evaluations.last[1][:expression]).to eq("#{cursor::FUNCTION}(100.0, 250.0)")
    end

    it 'goes nowhere and reads nothing before the operation starts or after it ends, and is not counted' do
      operating do |frame|
        socket.say(hover(frame))
        sleep 0.3
        expect(cdps.first.inputs).to be_empty
        socket.say(mouse(frame, 'down'))
        socket.say(mouse(frame, 'up'))
        socket.say(hover(frame))
        wait_until { evaluations.size == 1 }
        wait_until { operator.pending_notice('chat-1')&.count == 2 }
        socket.say(type: 'operation-end', stream: frame['stream'])
        wait_until { socket.operation('ended').any? }
        sent = cdps.first.inputs.size
        socket.say(hover(frame, x: 0.7))
        sleep 0.3
        expect(cdps.first.inputs.size).to eq(sent)
      end
      expect(evaluations.size).to eq(1)
      expect(cdps.first.inputs.count { |_, p| p[:type] == 'mouseMoved' }).to eq(1)
      # The press and the release; the hover is not counted.
      expect(operator.pending_notice('chat-1').count).to eq(2)
    end

    it 'sends no hover while the button is held, and no held move without it' do
      operating do |frame|
        socket.say(mouse(frame, 'down'))
        socket.say(hover(frame, x: 0.2))
        socket.say(mouse(frame, 'move', x: 0.3))
        socket.say(mouse(frame, 'up', x: 0.3))
        socket.say(mouse(frame, 'move', x: 0.4))
        wait_until { cdps.first.inputs.size == 3 }
        sleep 0.2
      end
      expect(cdps.first.inputs.map { |_, p| [p[:type], p[:buttons]] })
        .to eq([['mousePressed', 1], ['mouseMoved', 1], ['mouseReleased', 0]])
    end

    it 'takes only a button that fits the action' do
      probes = []
      operating do |frame|
        probes = [mouse(frame, 'down', buttons: 0), mouse(frame, 'up', buttons: 1), mouse(frame, 'move', buttons: 2),
                  mouse(frame, 'move', buttons: '0'), mouse(frame, 'move').except(:buttons)]
      end
      probes.each do |probe|
        page = OperationPageSocket.new
        operating(page) do |frame|
          page.say(probe)
          page.say(mouse(frame, 'down'))
          sleep 0.2
        end
        expect(page.of('operation')).to be_empty
        expect(cdps.last.inputs).to be_empty
      end
    end
  end

  it 'tells where the page is scrolled only in finite numbers' do
    viewport = Monadic::WorkScreen::Viewport
    good = { 'cssVisualViewport' => { 'pageX' => 0, 'pageY' => 10, 'clientWidth' => 800, 'clientHeight' => 500 },
             'cssContentSize' => { 'width' => 800, 'height' => 3000 } }
    expect(viewport.scroll(good)).to eq(top: 10, height: 3000, view: 500)
    [Float::NAN, Float::INFINITY, '3000', nil, -1].each do |bad|
      expect(viewport.scroll(good.merge('cssContentSize' => { 'width' => 800, 'height' => bad }))).to be_nil
      expect(viewport.scroll(good.merge('cssVisualViewport' => good['cssVisualViewport'].merge('pageY' => bad)))).to be_nil
    end
  end

  it 'lets go of what was held before the connection closes when the page leaves' do
    operating do |frame|
      socket.say(mouse(frame, 'down'))
      wait_until { cdps.first.inputs.any? }
    end
    expect(cdps.first.inputs.last[1][:type]).to eq('mouseReleased')
    expect(operator.claim('chat-1', 1, Object.new)).to be_a(Integer)
  end
end
