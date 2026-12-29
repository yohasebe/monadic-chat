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
    puts JSON.generate(given[:pages] ? results(given[:pages]) : packets(**given[:packets]))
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

  it "lets no packet of WebRTC out, by the browser's policy alone as well" do
    expect(ask(packets: { named: true, free: true })).to include("received" => be > 0, "said" => ["page sends", "frame sends"])
    expect(ask(packets: { named: true })).to eq("received" => 0, "said" => ["page sends", "frame sends"])
    expect(ask(packets: { named: false })).to include("received" => 0, "said" => include("page has no WebRTC"))
  end
end
