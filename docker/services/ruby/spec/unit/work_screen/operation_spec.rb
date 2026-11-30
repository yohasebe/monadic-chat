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
    attr_accessor :behave, :seen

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
        { 'cssVisualViewport' => { 'pageX' => 0, 'pageY' => 0, 'clientWidth' => 1000, 'clientHeight' => 500 },
          'contentSize' => { 'width' => 1000 }, 'cssContentSize' => { 'width' => 1000 } }
      when 'Page.captureScreenshot' then { 'data' => 'FIRST' }
      when 'Target.getTargetInfo'
        { 'targetInfo' => { 'url' => 'https://example.com/form?q=1', 'title' => 'Form' } }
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
    operator.enabled = false
  end

  def stream_for(page = socket)
    Monadic::WorkScreen::Stream.new(page, connector: ->(_url) { OperationCdp.new.tap { |c| cdps << c } })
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

  def mouse(frame, action, x: 0.5, y: 0.5, clicks: 1, modifiers: 0)
    { type: 'mouse', stream: frame['stream'], n: frame['n'], action: action, x: x, y: y, clicks: clicks,
      modifiers: modifiers }
  end

  def key(frame, action, name, modifiers: 0)
    { type: 'key', stream: frame['stream'], n: frame['n'], action: action, key: name, modifiers: modifiers }
  end

  def text(frame, value, n: frame['n'])
    { type: 'text', stream: frame['stream'], n: n, text: value }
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
                 Browser.setDownloadBehavior Page.getLayoutMetrics Page.captureScreenshot Page.startScreencast]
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
        socket.say({ type: 'mouse', stream: 1, n: 1, action: 'down', x: 0.5, y: 0.5, clicks: 1, modifiers: 0 })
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

    it 'shows the dialog on the page only, takes no input while it is open, and closes it when asked' do
      operating do |frame|
        open_dialog(cdps.first)
        socket.say(mouse(frame, 'down'))
        wait_until { socket.operation('refused').any? }
        socket.say(type: 'dialog-close', stream: frame['stream'])
        wait_until { socket.of('dialog').size == 2 }
      end
      expect(socket.of('dialog').first).to include('state' => 'open', 'kind' => 'confirm', 'text' => 'Leave? Really')
      expect(socket.operation('refused').first['reason']).to eq('dialog')
      expect(cdps.first.sent('Page.handleJavaScriptDialog').map { |c| c[1] }).to eq([{ accept: false }])
      expect(cdps.first.inputs).to be_empty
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

  it 'lets go of what was held before the connection closes when the page leaves' do
    operating do |frame|
      socket.say(mouse(frame, 'down'))
      wait_until { cdps.first.inputs.any? }
    end
    expect(cdps.first.inputs.last[1][:type]).to eq('mouseReleased')
    expect(operator.claim('chat-1', 1, Object.new)).to be_a(Integer)
  end
end
