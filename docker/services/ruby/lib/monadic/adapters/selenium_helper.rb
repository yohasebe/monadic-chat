require 'uri'
require_relative '../shell'
require_relative '../utils/public_address'
require_relative '../shared_tools/browser_owner'
require_relative '../shared_tools/response_report'
require_relative '../utils/extra_logger'

module MonadicHelper
  def fetch_web_content(url: "")
    selenium_fetch(url: url)
  end

  SELENIUM_FETCH_TIMEOUT = 120
  SELENIUM_FETCH_ERRORS = {
    invalid_url: "Error occurred: Only http and https addresses can be fetched.",
    blocked_address: "Error occurred: This address is on a local or private network, which is not fetched.",
    failed: "Error occurred: The page could not be read."
  }.freeze

  # Fetches a page as Markdown. The fetcher prints it (no file is made in
  # the shared folder). The address goes to the fetcher as one argument,
  # with no shell; one that is not public (PublicAddress) is not fetched,
  # and a page any answer of which did not come from a public address
  # (ResponseReport) is not given.
  # A failure is one of SELENIUM_FETCH_ERRORS.
  def selenium_fetch(url: "")
    url = url.to_s
    return SELENIUM_FETCH_ERRORS[:invalid_url] unless url.match?(/\A#{URI::DEFAULT_PARSER.make_regexp(%w[http https])}\z/)
    return SELENIUM_FETCH_ERRORS[:blocked_address] unless Monadic::Utils::PublicAddress.public_url?(url)

    argv = ["webpage_fetcher.py", "--url", url, "--mode", "md", "--output", "stdout"]
    # The fetcher opens a browser session of its own: it takes a slot.
    MonadicSharedTools::BrowserOwner.with_job do
      stdout, stderr, status = Monadic::Shell.exec(container: :python, argv: argv, timeout: SELENIUM_FETCH_TIMEOUT,
                                                   log: false)
      page = stdout.to_s.dup.force_encoding("UTF-8").scrub.strip
      next SELENIUM_FETCH_ERRORS[:failed] unless status&.success? && !page.empty?

      # A page any answer of which came from a local or private address (a
      # redirect, a name that resolved there, the page's own requests) gives
      # nothing.
      next page if MonadicSharedTools::ResponseReport.public?(stdout: stdout, stderr: stderr)

      Monadic::Utils::ExtraLogger.log { "[selenium_fetch] Page refused: an answer was not from a public address" }
      SELENIUM_FETCH_ERRORS[:blocked_address]
    end
  rescue MonadicSharedTools::BrowserOwner::Refused => e
    "Error occurred: #{e.message}"
  rescue Monadic::Shell::TimedOut, SystemCallError
    SELENIUM_FETCH_ERRORS[:failed]
  end
end
