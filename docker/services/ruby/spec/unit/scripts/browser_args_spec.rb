# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/monadic/work_screen/app_page"

RSpec.describe "The arguments of a browser that opens a page from the web" do
  scripts = File.expand_path("../../../../python/scripts/cli_tools", __dir__)

  it "name the checks of a connection to the private network, in both scripts that start one" do
    expect(File.read(File.join(scripts, "browser_args.py")))
      .to include('"--enable-features=LocalNetworkAccessChecksWebSockets,LocalNetworkAccessChecksWebRTC"')
    expect(File.read(File.join(scripts, "web_navigator.py"))[/^CHROME_ARGS = \[.*?^\]/m]).to include("LOCAL_NETWORK_CHECKS,")
    expect(File.read(File.join(scripts, "webpage_fetcher.py"))).to include("options.add_argument(LOCAL_NETWORK_CHECKS)")
  end

  it "keep WebRTC behind the proxy in the chat's browser, by the name an application asks for" do
    policy = Monadic::WorkScreen::AppPage::WEBRTC_POLICY
    expect(File.read(File.join(scripts, "browser_args.py"))).to include("WEBRTC_POLICY = \"#{policy}\"")
    expect(File.read(File.join(scripts, "web_navigator.py"))[/^CHROME_ARGS = \[.*?^\]/m]).to include("WEBRTC_POLICY,")
  end

  it "keep a browser started without a network off it" do
    expect(File.read(File.join(scripts, "browser_args.py")))
      .to include('"--proxy-server=http://127.0.0.1:9"', '"--proxy-bypass-list=<-loopback>"', '"--host-resolver-rules=MAP * ~NOTFOUND"')
    expect(File.read(File.join(scripts, "web_navigator.py"))).to include('"args": CHROME_ARGS + (NO_NETWORK if args.sealed else [])')
  end

  it "name features once: Chrome takes only the last list" do
    %w[web_navigator.py webpage_fetcher.py page_responses.py].each do |name|
      expect(File.read(File.join(scripts, name))).not_to include("--enable-features")
    end
  end
end
