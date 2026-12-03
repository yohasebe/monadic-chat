# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"
require_relative "../../../lib/monadic/shared_tools/response_report"
require_relative "../../../lib/monadic/adapters/selenium_helper"

# A one-off browser's page is used only when every answer it received
# (documents, redirects, frames, the page's own requests) came from a public
# address.
RSpec.describe MonadicSharedTools::ResponseReport do
  def line(*answers)
    "#{described_class::PREFIX}#{JSON.generate(responses: answers)}\n"
  end

  def judge(stderr, stdout: "# Page\n")
    described_class.public?(stdout: stdout, stderr: "Loading URL\n#{stderr}")
  end

  def answer(url, address)
    { url: url, address: address }
  end

  let(:document) { answer("https://example.com/", "93.184.216.34") }

  it "takes a page whose answers all came from public addresses" do
    expect(judge(line(document, answer("https://cdn.example/app.js", "[2606:2800:220:1::1]"),
                      answer("data:image/png;base64,AAAA", "")))).to be(true)
  end

  it "refuses a public document whose fetch came from a private address" do
    expect(judge(line(document, answer("https://api.example/data", "192.168.1.20")))).to be(false)
  end

  it "refuses a page that reached a local host by name, a redirect or a frame" do
    expect(judge(line(document, answer("http://selenium_service:4444/status", "172.18.0.2")))).to be(false)
    expect(judge(line(answer("https://example.com/", "93.184.216.34"), answer("http://127.1/", "127.0.0.1")))).to be(false)
    expect(judge(line(document, answer("https://frame.example/", "169.254.169.254")))).to be(false)
    expect(judge(line(answer("https://rebind.example/", "10.0.0.2")))).to be(false)
  end

  it "refuses an answer that came from no address (the cache, a service worker, a WebSocket handshake)" do
    expect(judge(line(document, answer("https://cdn.example/app.js", "")))).to be(false)
    expect(judge(line(document, answer("wss://ws.example/", "")))).to be(false)
  end

  it "reads the report strictly" do
    expect(judge("")).to be(false)
    expect(judge(line(document) + line(document))).to be(false)
    expect(judge(line(document), stdout: "# Page\n#{line(document)}")).to be(false)
    expect(judge("#{described_class::PREFIX}not json\n")).to be(false)
    expect(judge("#{described_class::PREFIX}{\"responses\": null}\n")).to be(false)
    expect(judge(line)).to be(false)
    expect(judge(line({ url: "https://example.com/" }))).to be(false)
    expect(judge(line({ address: "93.184.216.34" }))).to be(false)
    expect(judge(line(answer("", "93.184.216.34")))).to be(false)
  end

  describe "the one-off browsers" do
    let(:local) { line(document, answer("http://host.docker.internal:8000/secret", "192.168.65.254")) }
    let(:ok) { instance_double(Process::Status, success?: true) }

    before { allow(MonadicSharedTools::BrowserOwner).to receive(:with_job).and_yield }

    it "fetch gives nothing of a page that reached a local address" do
      helper = Class.new { include MonadicHelper }.new
      allow(Monadic::Shell).to receive(:exec).and_return(["# Secret from the computer\n", local, ok])
      result = helper.selenium_fetch(url: "https://example.com/")
      expect(result).to start_with("Error occurred:")
      expect(result).not_to include("Secret")

      allow(Monadic::Shell).to receive(:exec).and_return(["# Page\n", line(document), ok])
      expect(helper.selenium_fetch(url: "https://example.com/")).to eq("# Page")
    end
  end
end
