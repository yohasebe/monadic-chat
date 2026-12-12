#!/usr/bin/env ruby
# frozen_string_literal: true

# Opens the development server's Web UI in the system browser.
#
# The server answers a browser only after it was let in. This asks the
# server for a ticket with the secret of its run (bin/dev_server.sh keeps it
# in the state folder, for this user only) and opens the entry page with the
# ticket after the #. The ticket is good once, for a minute. Neither the
# secret nor the ticket is printed.

require "net/http"
require "rbconfig"

module DevBrowser
  TICKET = /\A\h{64}\z/
  SECRET_FILE = File.join(Dir.home, "monadic", "state", "app-secret")
  NOT_RUNNING = "The development server gave no ticket. Start it first (rake server:debug)."
  NOT_OPENED = "The system did not open a browser."

  module_function

  def entry_url(secret_file: SECRET_FILE, port: 4567)
    secret = File.read(secret_file).strip
    answer = Net::HTTP.start("127.0.0.1", port, open_timeout: 5, read_timeout: 5) do |http|
      http.post("/enter/ticket", "", "Authorization" => "Bearer #{secret}", "Host" => "localhost:#{port}")
    end
    return nil unless answer.code == "200" && answer.body.to_s.match?(TICKET)

    "http://localhost:#{port}/enter##{answer.body}"
  rescue SystemCallError, IOError, Timeout::Error
    nil
  end

  def system_opener
    command = case RbConfig::CONFIG["host_os"]
              when /darwin/ then ["open"]
              when /mswin|mingw|cygwin/ then ["cmd", "/c", "start", ""]
              else ["xdg-open"]
              end
    # What the command prints is not shown: it may name the address.
    ->(url) { system(*command, url, out: File::NULL, err: File::NULL) }
  end

  # nil when the browser was asked to open; what to say otherwise.
  def problem(opener: system_opener, **where)
    url = entry_url(**where)
    return NOT_RUNNING unless url

    NOT_OPENED unless opener.call(url)
  end

  # true when the browser was asked to open.
  def open(**how)
    problem(**how).nil?
  end
end

if $PROGRAM_NAME == __FILE__
  problem = DevBrowser.problem
  abort problem if problem
  puts "Opening the Web UI in the browser."
end
