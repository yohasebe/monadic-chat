# frozen_string_literal: true

require 'json'
require_relative '../../lib/monadic/utils/shared_path_guard'
require_relative '../../lib/monadic/utils/selenium_helper'
require_relative '../../lib/monadic/shared_tools/browser_owner'

module AutoForge
  # Opens a page in the browser container and says what came of it.
  class PageCheck
    include Monadic::Utils::SeleniumHelper

    class Unavailable < StandardError; end

    LIMIT = 20

    # run: runs a command (an array) in the Python container and gives its output.
    def initialize(&run)
      @run = run
    end

    # { loaded:, errors:, javascript_errors: and requests_outside:
    # (nil when they could not be read), warnings:, elements:, load_ms:, screenshot: }
    def call(file)
      path = Monadic::Utils::SharedPathGuard.command_path(file, container: 'python')
      raise Unavailable, 'The page is not in the shared folder.' unless path

      missing = check_selenium_or_error
      raise Unavailable, missing.values_at(:error, :suggestion).compact.join(' ') if missing

      # The check opens a browser session of its own: it takes a slot.
      output = MonadicSharedTools::BrowserOwner.with_job { @run.call(['debug_html.py', '--json', path]) }.to_s
      told(JSON.parse(output[/^\{.*\}/m].to_s))
    rescue MonadicSharedTools::BrowserOwner::Refused => e
      raise Unavailable, e.message
    rescue JSON::ParserError
      raise Unavailable, 'The check gave no result.'
    end

    private

    def told(result)
      { loaded: result['success'] == true,
        errors: list(result['errors']),
        javascript_errors: result['checked_errors'] ? list(result['javascript_errors']) : nil,
        requests_outside: result['checked_errors'] ? list(result['requests_outside']) : nil,
        warnings: list(result['warnings']),
        elements: list(result['functionality_tests']),
        load_ms: result.dig('performance', 'loadTime'),
        screenshot: result['screenshot'] }
    end

    def list(items)
      Array(items).first(LIMIT)
    end
  end
end
