"""Chrome arguments every browser that opens a page from the web is started with."""

# Chrome asks before a page of a public site connects to a local or private
# network address, and nobody answers here, so it is refused. For WebSockets
# and WebRTC these checks are off unless named; neither passes through the
# requests the server watches.
LOCAL_NETWORK_CHECKS = (
    "--enable-features=LocalNetworkAccessChecksWebSockets,LocalNetworkAccessChecksWebRTC"
)

# WebRTC sends nothing past the proxy a page is given: a page with a proxy that
# is not there (an application the AI made) has no network this way either.
WEBRTC_POLICY = "--webrtc-ip-handling-policy=disable_non_proxied_udp"
