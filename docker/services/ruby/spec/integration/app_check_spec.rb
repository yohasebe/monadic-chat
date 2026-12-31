# frozen_string_literal: true

require "spec_helper"
require "json"
require "open3"

# The check of a web application (WorkScreen::AppCheck) in the Chrome that is
# shipped, from the Ruby container. APP_CHECK_ROOT: the folder there that holds
# lib, when it is not the one shipped.
RSpec.describe "The check of a web application", :integration do
  trial = <<~'RUBY'
    require "json"
    require "net/http"
    require "socket"
    CONFIG = {} unless defined?(CONFIG)
    require File.join(ARGV[0], "lib/monadic/work_screen")
    require File.join(ARGV[0], "lib/monadic/work_screen/app_check")
    Check = Monadic::WorkScreen::AppCheck
    Sealed = Monadic::WorkScreen::SealedPage

    # Yields a browser session started with arguments.
    def session(arguments)
      base = URI("http://#{Monadic::WorkScreen::SELENIUM}/session")
      wanted = { capabilities: { alwaysMatch: { browserName: "chrome", "goog:chromeOptions": { args: arguments } } } }
      id = JSON.parse(Net::HTTP.post(base, JSON.generate(wanted), "Content-Type" => "application/json").body).dig("value", "sessionId")
      yield id
    ensure
      Net::HTTP.start(base.host, base.port) { |http| http.delete("/session/#{id}") } if id
    end

    PLAIN = %w[--headless=new --no-sandbox --disable-dev-shm-usage]

    # What the page did when its steps were done, and how many connections
    # reached this container from it (after one of a plain browser).
    def operated(body, steps)
      listener = TCPServer.new("0.0.0.0", 0)
      reached = 0
      Thread.new { loop { listener.accept.close; reached += 1 } }
      host = UDPSocket.new.tap { |out| out.connect(*Monadic::WorkScreen::SELENIUM.split(":")) }.addr[3]
      address = "http://#{host}:#{listener.addr[1]}/"
      session(PLAIN) do |id|
        Net::HTTP.post(URI("http://#{Monadic::WorkScreen::SELENIUM}/session/#{id}/url"), JSON.generate(url: address), "Content-Type" => "application/json")
      end
      plain = reached
      session([*PLAIN, Sealed::WEBRTC_POLICY]) do |id|
        found = Check.run(id, "<!DOCTYPE html><title>t</title><body>#{body.gsub('SINK', address)}", steps: Monadic::WorkScreen::AppSteps.read(steps))
        found.delete(:picture)
        sleep 0.5
        found.merge(plain: plain, reached: reached - plain)
      end
    end

    def results(pages)
      pages.to_h do |name, body|
        session([*PLAIN, Sealed::WEBRTC_POLICY]) do |id|
          found = Check.run(id, "<!DOCTYPE html><title>t</title><body>#{body}")
          picture = found.delete(:picture)
          [name, found.merge(size: picture && picture.b[16, 8].unpack("NN"))]
        end
      end
    end

    # UDP packets of WebRTC that reach this container from a page and from a
    # frame in it. named: the page keeps WebRTC's names; free: the browser
    # sends past the proxy.
    def packets(named:, free: false)
      socket = UDPSocket.new
      socket.bind("0.0.0.0", 0)
      received = 0
      Thread.new { loop { socket.recvfrom(2000); received += 1 } }
      policy = Sealed::WEBRTC_POLICY
      constant(:WITHOUT_WEBRTC, "0") if named
      constant(:WEBRTC_POLICY, "--headless=new") if free
      # The address of this container on the browser's network.
      host = UDPSocket.new.tap { |out| out.connect(*Monadic::WorkScreen::SELENIUM.split(":")) }.addr[3]
      page = <<~HTML
        <title>t</title><body><script>
        const send = (from, name) => {
          if (!from.RTCPeerConnection) return console.warn(name + ' has no WebRTC');
          const peer = new from.RTCPeerConnection({ iceServers: [{ urls: 'stun:#{host}:#{socket.addr[1]}' }] });
          (window.kept ||= []).push(peer);
          peer.createDataChannel('a');
          peer.createOffer().then(offer => peer.setLocalDescription(offer));
          console.warn(name + ' sends');
        };
        const frame = document.createElement('iframe');
        document.body.append(frame);
        send(window, 'page');
        send(frame.contentWindow, 'frame');
        </script>
      HTML
      said = session(free ? PLAIN : [*PLAIN, policy]) { |id| Check.run(id, page)[:warnings] }
      { received: received, said: said.map { |entry| entry["message"] } }
    end

    # (Each trial is a process of its own: nothing is put back.)
    def constant(name, value)
      Sealed.send(:remove_const, name)
      Sealed.const_set(name, value)
    end

    given = JSON.parse(ARGV[1], symbolize_names: true)
    puts JSON.generate(if given[:pages] then results(given[:pages])
                       elsif given[:steps] then operated(given[:body], given[:steps])
                       else packets(**given[:packets])
                       end)
  RUBY

  define_method(:ask) do |given|
    root = ENV.fetch("APP_CHECK_ROOT", "/monadic")
    out, err, status = Open3.capture3("docker", "exec", "-i", "monadic-chat-ruby-container", "ruby", "-", root,
                                      JSON.generate(given), stdin_data: trial)
    raise "The check did not run: #{err[-800..] || err}" unless status.success?

    JSON.parse(out.lines.last)
  end

  it "finds a page's errors and requests, and nothing in one that has none" do
    results = ask(pages: {
      fine: "<button>b</button><script>localStorage.setItem('a','1');if(localStorage.getItem('a')!=='1')throw new Error('lost')</script>",
      error: "<script>missing_function()</script>",
      request: "<img src='http://127.0.0.1:4444/a.png'><script>fetch('http://127.0.0.1:4444/status').catch(()=>{})</script>"
    })
    expect(results["fine"]).to include("loaded" => true, "errors" => [], "javascript_errors" => [], "requests_outside" => [],
                                       "warnings" => [], "size" => [1280, 900])
    expect(results["error"]["javascript_errors"].to_s).to include("missing_function")
    expect(results["request"]).to include("javascript_errors" => [])
    expect(results["request"]["requests_outside"].map { |entry| entry["message"] })
      .to contain_exactly("img-src: http://127.0.0.1:4444/a.png", "connect-src: http://127.0.0.1:4444/status")
  end

  it "ends with a page that never does, and takes nothing for the application's that is not" do
    results = ask(pages: {
      endless: "<script>addEventListener('load',()=>setTimeout(()=>{while(true){}},300))</script>",
      dialogs: "<script>setInterval(()=>alert('again'),1)</script>",
      again: "<script>location.reload()</script>",
      away: "<script>setTimeout(()=>location.href='http://127.0.0.1:4444/',100)</script>"
    })
    expect(results["endless"]).to include("errors" => [include("stopped answering")], "size" => nil)
    expect(results["dialogs"]).to include("errors" => [], "size" => [1280, 900])
    expect(results.values_at("again", "away")).to all(include("errors" => [include("left the application")], "size" => nil))
  end

  it "operates an application" do
    found = ask(body: <<~HTML, steps: [{ action: "fill", target: "Item", value: "りんご" }, { action: "choose", target: "Kind", value: "Fruit" },
      <label>Item <input id="item"></label><label>Kind <select id="kind"><option>Bread</option><option>Fruit</option></select></label>
      <button onclick="add()">Add</button><ul id="list"></ul>
      <script>function add() { const row = document.createElement('li'); row.innerHTML = `${item.value} (${kind.value}) <button>Delete</button>`;
        row.querySelector('button').onclick = () => { if (confirm('Delete it?')) row.remove(); }; list.append(row); }</script>
    HTML
                                       { action: "press", target: "Add" }, { action: "press", target: "Delete", dialog: "accept" }])
    expect(found["steps"].map { |step| step["result"] }).to eq(%w[done done done done])
    expect(found["steps"][2]["appeared"]).to eq(["りんご (Fruit) Delete"])
    expect(found["steps"][3]).to include("gone" => ["りんご (Fruit) Delete"], "now" => "no longer on the page",
                                         "dialogs" => [{ "type" => "confirm", "message" => "Delete it?", "answer" => "accepted" }])
    expect(found).to include("errors" => [], "javascript_errors" => [])
  end

  it "lets nothing out when it is operated, and gives no file" do
    found = ask(body: <<~HTML, steps: %w[send window form file down].map { |name| { action: "press", target: name } })
      <button onclick="fetch('SINKa').catch(() => 0); navigator.sendBeacon('SINKb'); new Image().src = 'SINKc'; window.open('SINKd')">send</button>
      <a href="SINKe" target="_blank" ping="SINKf">window</a><form action="SINKg" target="_blank"><button>form</button></form>
      <input type="file" id="pick" style="display:none"><button onclick="pick.click()">file</button><a href="SINKh" download ping="SINKi">down</a>
    HTML
    expect(found["steps"].size).to eq(5)
    expect(found["steps"].map { |step| step["result"] }).to all(eq("done"))
    expect(found).to include("plain" => be > 0, "reached" => 0)
    expect(found["warnings"].to_s).to include("asked for a file")
  end

  it "lets no packet of WebRTC out, by the browser's policy alone as well" do
    expect(ask(packets: { named: true, free: true })).to include("received" => be > 0, "said" => ["page sends", "frame sends"])
    expect(ask(packets: { named: true })).to eq("received" => 0, "said" => ["page sends", "frame sends"])
    expect(ask(packets: { named: false })).to include("received" => 0, "said" => include("page has no WebRTC"))
  end
end
