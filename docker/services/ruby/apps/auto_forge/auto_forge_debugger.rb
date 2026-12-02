# frozen_string_literal: true

require 'json'
require 'open3'
require_relative '../../lib/monadic/utils/shared_path_guard'
require_relative '../../lib/monadic/shared_tools/browser_owner'
require 'fileutils'
require_relative '../../lib/monadic/utils/environment'

module AutoForge
  class Debugger
    include Monadic::Utils::SeleniumHelper

    def initialize(context = {})
      @context = context || {}
    end

    def debug_html(html_path, options = {})
      html_path = Monadic::Utils::SharedPathGuard.resolve_in_shared(html_path, extensions: %w[.html .htm])
      return { success: false, error: "Invalid shared HTML path" } unless html_path

      start_time = Time.now
      puts "[AutoForgeDebugger] Starting debug at #{start_time.strftime('%Y-%m-%d %H:%M:%S')}" if CONFIG && CONFIG["EXTRA_LOGGING"]

      unless File.exist?(html_path)
        return {
          success: false,
          error: "HTML file not found: #{html_path}"
        }
      end

      # Check if Selenium container is available (with retries)
      if error = check_selenium_or_error
        puts "[AutoForgeDebugger] Selenium not available after retries" if CONFIG && CONFIG["EXTRA_LOGGING"]
        return error
      end

      puts "[AutoForgeDebugger] Selenium available, executing debug" if CONFIG && CONFIG["EXTRA_LOGGING"]

      # Execute the debug script directly
      result = execute_debug_script(html_path, options)

      # Parse and return results
      formatted_result = format_debug_results(result)

      end_time = Time.now
      duration = end_time - start_time
      puts "[AutoForgeDebugger] Debug completed at #{end_time.strftime('%Y-%m-%d %H:%M:%S')}" if CONFIG && CONFIG["EXTRA_LOGGING"]
      puts "[AutoForgeDebugger] Debug duration: #{duration.round(2)} seconds" if CONFIG && CONFIG["EXTRA_LOGGING"]

      # Add timing info to result
      formatted_result[:debug_timing] = {
        start_time: start_time.strftime('%Y-%m-%d %H:%M:%S'),
        end_time: end_time.strftime('%Y-%m-%d %H:%M:%S'),
        duration: duration.round(2)
      }

      formatted_result
    end

    private

    def execute_debug_script(html_path, options = {})
      # Use send_command from MonadicApp (same as web_insight)
      # This handles Docker execution properly through the established pattern

      # Validate the real shared path before translating it to Python's mount.
      html_path = Monadic::Utils::SharedPathGuard.resolve_in_shared(html_path, extensions: %w[.html .htm])
      container_html_path = Monadic::Utils::SharedPathGuard.command_path(html_path, container: "python")
      return { 'success' => false, 'errors' => ['Invalid shared HTML path'] } unless container_html_path

      # The path is absolute (never read as an option) and names the user's
      # project: the command is not logged.
      command = ["debug_html.py", "--json", container_html_path]

      result = nil
      puts "[AutoForgeDebugger] Running debug_html.py" if CONFIG && CONFIG["EXTRA_LOGGING"]

      # The check opens a browser session of its own: it takes a slot.
      output = begin
        MonadicSharedTools::BrowserOwner.with_job do
          # Use send_command if available (when included in MonadicApp)
          if respond_to?(:send_command)
            send_command(command: command, container: "python", log: false)
          else
            # Fallback to direct docker exec (for standalone use)
            Open3.capture2e(
              "docker", "exec", "-w", "/monadic/data", "monadic-chat-python-container",
              "python", "/monadic/scripts/utilities/debug_html.py", "--json", container_html_path
            ).first
          end
        end
      rescue MonadicSharedTools::BrowserOwner::Refused => e
        return { 'success' => false, 'errors' => [e.message] }
      end

      begin
        result = JSON.parse(output)
      rescue JSON::ParserError => e
        result = {
          'success' => false,
          'errors' => ["Failed to parse debug output: #{e.message}", "Raw output: #{output[0..500]}"]
        }
      end

      result
    end

    def format_debug_results(result)
      return { success: false, error: "No debug results" } unless result

      formatted = {
        success: result['success'],
        summary: []
      }

      # Add summary information
      if result['success']
        formatted[:summary] << "✅ Page loaded successfully"
      else
        formatted[:summary] << "❌ Page failed to load"
      end

      # JavaScript errors
      formatted[:javascript_errors] = result['javascript_errors'] || []
      if formatted[:javascript_errors].empty?
        formatted[:summary] << "✅ No JavaScript errors detected"
      else
        formatted[:summary] << "⚠️  Found #{formatted[:javascript_errors].length} JavaScript error(s)"
      end

      # Warnings - will be processed and filtered later
      raw_warnings = result['warnings'] || []

      # Functionality tests
      formatted[:functionality_tests] = result['functionality_tests'] || []
      if formatted[:functionality_tests].any?
        passed = formatted[:functionality_tests].count { |t| t['passed'] }
        total = formatted[:functionality_tests].length
        formatted[:summary] << "🧪 #{passed}/#{total} functionality tests passed"
      end

      # Performance metrics
      if result['performance'] && result['performance']['loadTime']
        load_time = result['performance']['loadTime']
        formatted[:performance] = result['performance']
        status = load_time < 1000 ? "⚡" : load_time < 3000 ? "🔄" : "🐌"
        formatted[:summary] << "#{status} Page load time: #{load_time}ms"
      end

      if result['console_logs'] && !result['console_logs'].empty?
        filtered_logs = result['console_logs'].reject do |log|
          log.to_s.include?("'WebDriver' object has no attribute 'get_log'")
        end
        formatted[:console_logs] = filtered_logs unless filtered_logs.empty?
      end

      # Filter warnings (remove WebDriver log warnings)
      filtered_warnings = raw_warnings.reject do |warning|
        warning.to_s.include?("'WebDriver' object has no attribute 'get_log'")
      end

      formatted[:warnings] = filtered_warnings
      if filtered_warnings.any?
        formatted[:summary] << "⚠️  Found #{filtered_warnings.length} warning(s)"
      elsif raw_warnings.any?
        # Had warnings but all were filtered out
        formatted[:summary] << "✅ No significant warnings"
      end

      formatted[:viewport] = result['viewport'] if result['viewport']

      # Keep screenshot filename for gallery_html display (no _image vision injection)
      if result['screenshot']
        formatted[:screenshot] = result['screenshot']
      end

      formatted
    end
  end
end
