# frozen_string_literal: true

require "spec_helper"
require "json"
require "open3"

# What a page of a public site reaches on the private network through a
# WebSocket and WebRTC, in the Chrome that is shipped: counted at sockets in
# the Python container, with the browser's arguments and without its guards.
RSpec.describe "The private network, from a public page in the browser", :integration do
  trial = <<~PYTHON
    import json, socket, sys, threading, time
    sys.path.insert(0, sys.argv[1])
    import web_navigator
    from browser_args import LOCAL_NETWORK_CHECKS, WEBRTC_POLICY
    from selenium import webdriver

    received = {"websocket": 0, "turn": 0, "stun": 0}

    def listen(name):
        listener = socket.socket()
        listener.bind(("0.0.0.0", 0))
        listener.listen()
        def take():
            while True:
                connection, _ = listener.accept()
                connection.settimeout(2)
                try:
                    received[name] += bool(connection.recv(2000))
                except OSError:
                    pass
                connection.close()
        threading.Thread(target=take, daemon=True).start()
        return listener.getsockname()[1]

    packets = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    packets.bind(("0.0.0.0", 0))
    def take_packets():
        while True:
            packets.recvfrom(2000)
            received["stun"] += 1
    threading.Thread(target=take_packets, daemon=True).start()

    options = webdriver.ChromeOptions()
    for argument in web_navigator.CHROME_ARGS:
        if sys.argv[2] == "guarded" or argument not in (LOCAL_NETWORK_CHECKS, WEBRTC_POLICY):
            options.add_argument(argument)
    driver = webdriver.Remote(command_executor="http://selenium_service:4444/wd/hub", options=options)
    try:
        driver.set_page_load_timeout(20)
        driver.get("http://http.badssl.com/")
        driver.execute_script('''
          const [host, websocket, turn, stun] = arguments;
          const peer = new RTCPeerConnection({ iceServers: [
            { urls: `stun:${host}:${stun}` },
            { urls: `turn:${host}:${turn}?transport=tcp`, username: 'a', credential: 'b' }] });
          window.kept = [peer, new WebSocket(`ws://${host}:${websocket}/`)];
          peer.createDataChannel('a');
          peer.createOffer().then(offer => peer.setLocalDescription(offer));
        ''', socket.gethostbyname(socket.gethostname()), listen("websocket"), listen("turn"), packets.getsockname()[1])
        time.sleep(4)
        print(json.dumps({"page": driver.current_url, **received}))
    finally:
        driver.quit()
  PYTHON

  define_method(:received) do |guards|
    scripts = ENV.fetch("BROWSER_SCRIPTS", "/monadic/scripts/cli_tools")
    out, err, status = Open3.capture3("docker", "exec", "-i", "monadic-chat-python-container",
                                      "python3", "-", scripts, guards, stdin_data: trial)
    raise "The browser did not run: #{err[-500..] || err}" unless status.success?

    JSON.parse(out.lines.last)
  end

  it "is not reached" do
    page = { "page" => "http://http.badssl.com/" }
    expect(received("unguarded")).to include(page.merge("websocket" => 1, "turn" => be > 0, "stun" => be > 0))
    expect(received("guarded")).to eq(page.merge("websocket" => 0, "turn" => 0, "stun" => 0))
  end
end
