# frozen_string_literal: true

require "spec_helper"
require "json"
require "open3"

# The page Auto Forge checks is code a model wrote. Counts the UDP packets
# that reach a socket in the Python container from WebRTC in such a page,
# in the Chrome that is shipped.
RSpec.describe "The network of a page Auto Forge checks", :integration do
  trial = <<~PYTHON
    import json, os, socket, sys, tempfile, threading
    sys.path.insert(0, sys.argv[1])
    import debug_html
    if sys.argv[2] == "open":
        debug_html.NO_NETWORK = []
    listener = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    listener.bind(("0.0.0.0", 0))
    received = []
    def listen():
        while True:
            listener.recvfrom(2048)
            received.append(1)
    threading.Thread(target=listen, daemon=True).start()
    address = "stun:%s:%d" % (socket.gethostbyname(socket.gethostname()), listener.getsockname()[1])
    page = """<title>t</title><script>
    const kept = [];
    const send = (from, name) => {
      const peer = new from.RTCPeerConnection({ iceServers: [{ urls: '%s' }] });
      kept.push(peer);
      peer.createDataChannel('a');
      peer.createOffer().then(offer => peer.setLocalDescription(offer));
      console.log('sends from the ' + name);
    };
    const frame = document.createElement('iframe');
    document.documentElement.append(frame);
    send(window, 'page');
    send(frame.contentWindow, 'frame');
    </script>""" % address
    with tempfile.TemporaryDirectory() as folder:
        path = os.path.join(folder, "page.html")
        with open(path, "w") as file:
            file.write(page)
        result = debug_html.debug_html(path)
    sends = sum("sends from the" in str(entry) for entry in result["console_logs"])
    print(json.dumps({"received": len(received), "sends": sends}))
  PYTHON

  define_method(:packets) do |network|
    scripts = ENV.fetch("PAGE_CHECK_SCRIPTS", "/monadic/scripts/utilities")
    out, err, status = Open3.capture3("docker", "exec", "-i", "monadic-chat-python-container",
                                      "python3", "-", scripts, network, stdin_data: trial)
    raise "The page check did not run: #{err[-500..] || err}" unless status.success?

    JSON.parse(out.lines.last)
  end

  it "lets no packet of WebRTC out, from the page or from a frame in it" do
    expect(packets("open")).to include("received" => be > 0, "sends" => 2)
    expect(packets("closed")).to eq("received" => 0, "sends" => 2)
  end
end
