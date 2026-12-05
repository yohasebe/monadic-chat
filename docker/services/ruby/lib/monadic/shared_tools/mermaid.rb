# frozen_string_literal: true

require 'cgi'
require 'json'
require 'fileutils'
require 'shellwords'
require_relative 'scratch_browser'
require_relative 'page_opener'
require_relative '../utils/tool_image_utils'
require_relative '../utils/shared_path_guard'
require 'securerandom'
require_relative '../utils/environment'
require_relative '../utils/container_dependencies'
require_relative '../workbench/chat_output'

module MonadicSharedTools
  # A Mermaid diagram checked by drawing it in a browser: the tool of the
  # `mermaid` group (Registry) and the tools of the Mermaid Grapher app.
  module Mermaid
    module Tools
      # Opens a page (its file:// address is the first argument) in the Selenium
      # browser and prints SUCCESS when Mermaid drew an SVG, or ERROR: and why.
      RENDER_NOT_CHECKED = "The diagram was drawn, but whether the browser showed it without an error could not be looked at"

      MERMAID_CHECK = <<~'PYTHON'
        import sys
        import time
        from selenium import webdriver
        from selenium.webdriver.common.by import By

        options = webdriver.ChromeOptions()
        options.add_argument("--headless")
        options.add_argument("--no-sandbox")
        options.add_argument("--disable-dev-shm-usage")

        # Try Docker network hostname first, fallback to localhost
        selenium_urls = [
            "http://monadic-chat-selenium-container:4444/wd/hub",
            "http://localhost:4444/wd/hub"
        ]

        driver = None
        for url in selenium_urls:
            try:
                driver = webdriver.Remote(command_executor=url, options=options)
                break
            except Exception:
                continue

        if not driver:
            raise Exception("Failed to connect to Selenium")

        try:
            driver.get(sys.argv[1])
            time.sleep(2)  # Wait for mermaid to render

            # Check for errors
            error_text = driver.find_element(By.ID, "error").text.strip()

            if error_text:
                print("ERROR: " + error_text)
            else:
                # Check if mermaid diagram was rendered
                if driver.find_elements(By.TAG_NAME, "svg"):
                    print("SUCCESS: Diagram rendered successfully")
                else:
                    print("ERROR: No SVG element found - diagram may have failed to render")
        finally:
            driver.quit()
      PYTHON

      def validate_mermaid_syntax(code:)
        raise ArgumentError, "Code cannot be empty" if code.to_s.strip.empty?

        sanitized_code = sanitize_mermaid_code(code)

        result = run_full_validation(sanitized_code, source: :validate_tool)

        format_tool_response(result)
      rescue StandardError => e
        format_tool_response(
          build_validation_payload(
            success: false,
            error: "Validation failed: #{e.message}",
            errors: [e.message]
          )
        )
      end

      # Draws the diagram in a browser of its own to check it, and gives
      # the model an image of it. With filename (a plain name), the code
      # that passed is also kept as a .mmd file in a run folder of the
      # chat's folder and shown on the work screen.
      def preview_mermaid(code:, filename: nil, session: nil, workbench: nil)
        sanitized_code = sanitize_mermaid_code(code)
        name = mermaid_file_name(filename)
        return format_tool_response(build_preview_payload(success: false, error: name[:error])) if name[:error]
        if name[:name] && !MonadicSharedTools::PageOpener.available?
          %i[python selenium].each do |service|
            Monadic::Utils::ContainerDependencies.start_service_async(service, reason: 'checking a diagram')
          end
          return format_tool_response(build_preview_payload(success: false, error: BROWSER_STARTING,
                                                            validated_code: sanitized_code))
        end

        # 1. Validate
        validation_payload = run_full_validation(sanitized_code, source: :preview_tool)
        return format_tool_response(validation_payload) unless validation_payload[:success]

        # 2. Generate HTML
        # Unique per call, so concurrent previews never share a file name
        timestamp = "#{Time.now.to_i}_#{SecureRandom.hex(4)}"
        # The page and its screenshots stay in the chat's folder (its browser's
        # capture folder), never at the top of the shared folder.
        scratch = MonadicSharedTools::BrowserOwner.capture_dir
        unless scratch
          return format_tool_response(build_preview_payload(success: false, error: "There is no chat folder for the preview.",
                                                            validated_code: sanitized_code))
        end

        html_filename = File.join(scratch, "mermaid_live_#{timestamp}.html")
        screenshot_filename = File.join(scratch, Monadic::Utils::ToolImageUtils.for_model_name)
        preview_name = screenshot_filename.delete_suffix(".png")
        shared_volume = Monadic::Utils::Environment.shared_volume
        html_path = File.join(shared_volume, html_filename)
        Monadic::Utils::SharedPathGuard.write_file!(html_path, mermaid_page(sanitized_code), strict: true)

        # 3. A browser session of its own for this preview (ScratchBrowser)
        file_url = "file:///monadic/data/#{html_filename}"
        MonadicSharedTools::ScratchBrowser.with_session(file_url) do |run, start_output|
          start_result = parse_mermaid_response(start_output)
          return format_tool_response(build_preview_error(start_result)) unless run && start_result[:success]

          # 4. Wait for Mermaid rendering
          sleep(3)

          # 4b. Verify the browser actually rendered a diagram, not Mermaid's error
          # graphic. Mermaid emits an <svg> even on a parse failure (the "bomb" icon
          # with aria-roledescription="error"), so a screenshot alone would happily
          # capture the error screen and report success. This closes the gap where
          # the lenient static pre-validation passes but the real render fails.
          err_output = run.call(%w[--action check_render_error])
          err_result = parse_mermaid_response(err_output)
          if err_result[:success] && err_result[:render_error]
            detail = err_result[:error_text].to_s.strip
            detail = "Mermaid failed to render the diagram." if detail.empty?
            return format_tool_response(build_preview_payload(
              success: false,
              error: "Diagram render error: #{detail}",
              validated_code: sanitized_code
            ))
          end

          # What the model is told of the check: that the browser drew the
          # diagram without Mermaid's error, or that this could not be looked at.
          checked = err_result[:success] ? "The diagram passed the preview" : RENDER_NOT_CHECKED
          no_image = "#{checked}; no image of it could be made for you to check."

          # 5. Capture full-page screenshot (resizes viewport or tiles for tall content)
          ss_output = run.call(%w[--action full_screenshot])
          ss_result = parse_mermaid_response(ss_output)

          if ss_result[:success] && ss_result[:tiled] && ss_result[:screenshots]
            # Tiled mode: multiple overlapping screenshots for tall diagrams
            image_files = copy_screenshot_tiles(ss_result[:screenshots], preview_name, shared_volume, scratch)
            if image_files.any?
              # No gallery_html — Mermaid diagrams are rendered as SVG directly by
              # the client-side MarkdownRenderer. Instead, inject via _image so the
              # LLM can verify the rendered diagram without showing it to the user.
              drawn_result(name[:name], sanitized_code, session, workbench,
                           "#{checked}; the #{image_files.size} tiled images of it follow for you to check.",
                           filename: image_files.first, tile_count: image_files.size, _image: image_files)
            else
              # The code drew: it is kept, as when a single image cannot be copied.
              drawn_result(name[:name], sanitized_code, session, workbench, no_image)
            end
          elsif ss_result[:success] && ss_result[:screenshot]
            # Single image mode: diagram fits in one capture
            src = File.join(shared_volume, scratch, File.basename(ss_result[:screenshot].to_s))
            dst = File.join(shared_volume, screenshot_filename)
            copied = begin
              Monadic::Utils::SharedPathGuard.copy_file!(src, dst)
              true
            rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError, IOError
              false
            end

            # No gallery_html: the screenshot is for the model to check the
            # drawing (_image), not shown to the user.
            if copied
              drawn_result(name[:name], sanitized_code, session, workbench,
                           "#{checked}; the image of it follows for you to check.",
                           filename: screenshot_filename, _image: screenshot_filename)
            else
              drawn_result(name[:name], sanitized_code, session, workbench, no_image)
            end
          else
            format_tool_response(build_preview_payload(
              success: false,
              error: ss_result[:error] || "Failed to capture screenshot",
              validated_code: sanitized_code
            ))
          end
        end
      rescue MonadicSharedTools::BrowserOwner::Refused => e
        format_tool_response(build_preview_payload(success: false, error: e.message, validated_code: sanitized_code))
      rescue StandardError => e
        format_tool_response(
          build_preview_payload(
            success: false,
            error: "Preview generation failed: #{e.message}"
          )
        )
      ensure
        # Only this preview's page: another preview may still be loading its
        # own. Preview images are read after the tool returns, so only stale
        # files are removed.
        if html_filename
          remove_preview_page(html_filename)
          cleanup_old_mermaid_files
        end
      end

      def analyze_mermaid_error(code:, error:)
        error_str = error.to_s.downcase
        suggestions = []

        # Common error patterns and their fixes
        error_patterns = {
          "parse error" => [
            "Check for missing semicolons or commas",
            "Verify all brackets and quotes are properly closed",
            "Ensure proper indentation (use spaces, not tabs)"
          ],
          "syntax error" => [
            "Verify the diagram type is correctly specified",
            "Check node and edge definitions match the diagram type",
            "Ensure all IDs are alphanumeric without spaces"
          ],
          "unknown diagram" => [
            "The diagram type might be misspelled",
            "Use one of: flowchart, sequenceDiagram, classDiagram, etc.",
            "Some diagram types require specific suffixes (e.g., stateDiagram-v2)"
          ],
          "invalid" => [
            "Check for special characters in node IDs",
            "Ensure labels with spaces are quoted",
            "Verify arrow syntax matches diagram type"
          ],
          "sankey" => [
            "Sankey diagrams use CSV format: source,target,value",
            "Do not use arrow notation (-->) in Sankey diagrams",
            "Each line should have exactly 3 comma-separated values"
          ]
        }

        # Find matching patterns and collect suggestions
        error_patterns.each do |pattern, fixes|
          if error_str.include?(pattern)
            suggestions.concat(fixes)
          end
        end

        # Add general suggestions if no specific match
        if suggestions.empty?
          suggestions = [
            "Verify the diagram type declaration is correct",
            "Check for proper syntax according to diagram type",
            "Ensure all special characters are properly escaped"
          ]
        end

        format_tool_response(
          {
            success: true,
            detected_error: error,
            suggestions: suggestions,
            quick_fixes: generate_quick_fixes(code, error),
            workflow_status: 'analysis_completed',
            next_action: 'apply_suggestions'
          }
        )
      end

      def fetch_mermaid_docs(diagram_type:)
        # Map common names to documentation URLs
        doc_urls = {
          "flowchart" => "https://mermaid.js.org/syntax/flowchart.html",
          "sequence" => "https://mermaid.js.org/syntax/sequenceDiagram.html",
          "class" => "https://mermaid.js.org/syntax/classDiagram.html",
          "state" => "https://mermaid.js.org/syntax/stateDiagram.html",
          "er" => "https://mermaid.js.org/syntax/entityRelationshipDiagram.html",
          "gantt" => "https://mermaid.js.org/syntax/gantt.html",
          "pie" => "https://mermaid.js.org/syntax/pie.html",
          "sankey" => "https://mermaid.js.org/syntax/sankey.html",
          "mindmap" => "https://mermaid.js.org/syntax/mindmap.html"
        }

        url = doc_urls[diagram_type.downcase] || "https://mermaid.js.org/intro/"

        format_tool_response(
          {
            success: true,
            documentation_url: url,
            hint: "Use fetch_web_content to read the latest syntax from this URL",
            workflow_status: 'reference_info',
            next_action: 'review_documentation'
          }
        )
      end

      private

      BROWSER_STARTING = 'The browser that checks diagrams is starting. Call preview_mermaid again in a moment.'

      # The .mmd name for filename: { name: } (nil when none was given), or
      # { error: } for a name that is not a plain name.
      def mermaid_file_name(filename)
        return { name: nil } if filename.nil?
        return { error: 'Invalid filename' } unless filename.is_a?(String)

        name = filename.strip
        name = 'diagram' if name.empty?
        if name.include?('/') || name.include?('\\') || name.start_with?('.')
          return { error: 'The filename must be a plain name, without a folder' }
        end

        { name: name.end_with?('.mmd') ? name : "#{name}.mmd" }
      end

      NOT_KEPT = 'The diagram drew, but its file could not be kept (%s). Do not call preview_mermaid again ' \
                 'for it: show the code in your reply as a Mermaid code block, which the chat draws.'

      # What a preview that drew gives back (images: what the model is given
      # to check it by). With a name, the code is kept and shown first: a
      # diagram that was asked for as a file and could not be kept is not a
      # success, and says so instead of asking for it to be drawn again.
      def drawn_result(name, code, session, workbench, checked, **images)
        kept = keep_mermaid(name, code, session, workbench)
        if kept && kept[:error]
          return format_tool_response(build_preview_payload(success: false, error: format(NOT_KEPT, kept[:error]),
                                                            validated_code: code, next_action: 'show_code_in_reply'))
        end

        { success: true, message: kept ? kept[:message] : checked, validated_code: code }.merge(images)
      end

      # Keeps the checked code as name in a run folder of the chat's folder
      # and shows it on the work screen: { message: } (what the model is
      # told of the file, shown or not), { error: } (why it was not kept),
      # or nil when no name was given.
      def keep_mermaid(name, code, session, workbench)
        return nil unless name

        app_name = (session && session.dig(:parameters, 'app_name')) || self.class.name
        job = Monadic::Workbench::ChatOutput.run_folder(session: session, workbench: workbench, app_name: app_name)
        return { error: 'there is no chat folder to keep it in' } unless job

        path = Monadic::Workbench::ChatOutput.keep(job, name, "#{code}\n")
        shown = Monadic::Workbench::ChatOutput.show(path, workbench)
        { message: Monadic::Workbench::ChatOutput.said('The diagram', path, shown: shown) }
      rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError, ArgumentError
        Monadic::Workbench::ChatOutput.drop_if_empty(job)
        { error: 'the file could not be written' }
      end

      # Copy tiled screenshot files to stable filenames and return the list
      def copy_screenshot_tiles(tile_filenames, base_name, shared_volume, scratch)
        tile_filenames.each_with_index.filter_map do |tile_file, idx|
          src = File.join(shared_volume, scratch, File.basename(tile_file.to_s))
          dst_name = "#{base_name}_tile#{idx + 1}.png"
          # Read and written as plain files of the shared folder, never through a link.
          Monadic::Utils::SharedPathGuard.copy_file!(src, File.join(shared_volume, dst_name))
          dst_name
        rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError, IOError
          nil
        end
      end

      # Parse JSON response from web_navigator.py
      def parse_mermaid_response(output)
        json_match = output.to_s.match(/\{.+\}/m)
        return { success: false, error: "No JSON response from navigator" } unless json_match

        JSON.parse(json_match[0], symbolize_names: true)
      rescue JSON::ParserError => e
        { success: false, error: "Failed to parse response: #{e.message}" }
      end

      # The Mermaid library the app carries (the one the work screen draws
      # with), read once.
      LIBRARY_PATH = File.expand_path('../../../public/vendor/js/mermaid.min.js', __dir__)
      # What the check page may load: nothing. Its scripts and styles are in
      # the page itself (the work screen's diagram frame has the same policy).
      PAGE_POLICY = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src 'none'; " \
                    "font-src 'none'; connect-src 'none'; frame-src 'none'; base-uri 'none'; form-action 'none'"
      # The longest diagram drawn, and Mermaid's settings: those of the work
      # screen's diagram frame (workbench-render.js).
      DIAGRAM_CHARS = 50_000
      MERMAID_SETTINGS = "startOnLoad: true, securityLevel: 'strict', theme: 'default', " \
                         "maxTextSize: #{DIAGRAM_CHARS}, maxEdges: 500"
      SETTINGS_INSIDE = 'Settings inside a diagram (%%{init: ...}%% or front matter) are not taken. Remove them.'

      def self.library
        @library ||= File.read(LIBRARY_PATH).gsub(%r{</script}i, '<\\/script')
      end

      # The page that draws code to check it: Mermaid from the app's own
      # copy, inside the page, which loads nothing from anywhere. error_box:
      # a place where what Mermaid reports is written, and a dark page (the
      # syntax check reads it).
      def mermaid_page(code, error_box: false)
        style = if error_box
                  'body { background: #1e1e1e; display: flex; justify-content: center; align-items: center; ' \
                    'min-height: 100vh; margin: 0; } ' \
                    '#error { color: red; font-family: monospace; white-space: pre-wrap; padding: 20px; } ' \
                    '.mermaid { background: white; padding: 20px; border-radius: 8px; }'
                else
                  'html, body { margin: 0; padding: 20px; background: white; } .mermaid { display: inline-block; }'
                end
        report = if error_box
                   "window.addEventListener('error', function (e) { " \
                     "document.getElementById('error').textContent = 'Error: ' + e.message; });\n" \
                     "mermaid.parseError = function (err) { " \
                     "document.getElementById('error').textContent = " \
                     "'Mermaid Error: ' + ((err && (err.str || err.message)) || err); };\n"
                 else
                   ''
                 end
        [
          '<!DOCTYPE html>', '<html>', '<head>', '<meta charset="utf-8">',
          %(<meta http-equiv="Content-Security-Policy" content="#{PAGE_POLICY}">),
          "<style>#{style}</style>", '</head>', '<body>',
          (error_box ? '<div id="error"></div>' : nil),
          '<div class="mermaid">', escape_mermaid_code_for_html(code), '</div>',
          "<script>#{Tools.library}</script>",
          "<script>#{report}mermaid.initialize({ #{MERMAID_SETTINGS} });</script>",
          '</body>', '</html>'
        ].compact.join("\n")
      end

      # Build error response for preview failures
      def build_preview_error(result)
        build_preview_payload(
          success: false,
          error: result[:error] || "Failed to start browser session"
        )
      end

      # Preview pages and images younger than this may still be in use by
      # another preview or check (a page) or not yet read by the vendor helper
      # of this or another session (an image, removed when it is read), so
      # they are left in place
      PREVIEW_IMAGE_MAX_AGE = 600

      # Remove the pages that previews and checks left behind and the preview
      # images, older than PREVIEW_IMAGE_MAX_AGE seconds
      def cleanup_old_mermaid_files
        shared_volume = Monadic::Utils::Environment.shared_volume
        %w[mermaid_live_*.html mermaid_test_*.html].flat_map { |name| [name, "conversations/*/work/.browser/#{name}"] }.each do |pattern|
          Dir.glob(File.join(shared_volume, pattern)).each do |f|
            # Another preview may remove its own file meanwhile
            next if Time.now - File.lstat(f).mtime < PREVIEW_IMAGE_MAX_AGE

            Monadic::Utils::SharedPathGuard.delete_file!(f)
          rescue StandardError
            next
          end
        end
        Monadic::Utils::ToolImageUtils.sweep_for_model
      end

      # Removes the page one preview or check wrote, once it is done with it
      def remove_preview_page(html_filename)
        path = File.join(Monadic::Utils::Environment.shared_volume, html_filename)
        (Monadic::Utils::SharedPathGuard.delete_file!(path) rescue nil)
      end

      def format_tool_response(payload)
        safe_payload = stringify_keys(payload)
        JSON.generate(safe_payload)
      rescue JSON::GeneratorError => e
        JSON.generate({ 'success' => false, 'error' => "Failed to encode tool response: #{e.message}" })
      end

      def stringify_keys(value)
        case value
        when Hash
          value.each_with_object({}) do |(k, v), memo|
            memo[k.to_s] = stringify_keys(v)
          end
        when Array
          value.map { |item| stringify_keys(item) }
        else
          value
        end
      end

      def build_validation_payload(result)
        normalized = normalize_hash(result)
        success = normalized.fetch(:success, normalized.fetch(:valid, false) && normalized[:error].nil? && normalized[:errors].nil?)
        normalized[:success] = success
        normalized[:workflow_status] ||= success ? 'validation_passed' : 'validation_failed'
        normalized[:next_action] ||= success ? 'request_preview' : 'revise_code'
        normalized
      end

      def build_preview_payload(result)
        normalized = normalize_hash(result)
        success = normalized.fetch(:success, normalized[:error].nil?)
        normalized[:success] = success
        normalized[:workflow_status] ||= success ? 'preview_completed' : 'preview_failed'
        normalized[:next_action] ||= success ? 'respond_to_user' : 'retry_preview'
        normalized
      end

      def normalize_hash(value)
        return {} unless value.is_a?(Hash)

        value.each_with_object({}) do |(key, val), memo|
          memo[key.to_sym] = val
        end
      end

      def sanitize_mermaid_code(code)
        return '' if code.nil?

        sanitized = CGI.unescapeHTML(code.to_s)
        sanitized = sanitized.gsub("\r\n", "\n")
        sanitized = sanitized.gsub(/[\u2028\u2029]/, "\n")
        sanitized = sanitized.gsub('\\"', '"')
        sanitized = sanitized.gsub('\\n', "\n")
        # Fold Western "smart" punctuation back to ASCII so LLM-pasted curly quotes
        # / typographic dashes don't break the Mermaid parser.
        #
        # CJK SAFETY (do NOT add these): the Japanese long-vowel mark U+30FC ("\u30FC",
        # e.g. \u30AF\u30ED\u30DE\u30C8\u30B0\u30E9\u30D5\u30A3\u30FC) and corner brackets U+300C/U+300D ("\u300C\u300D") are
        # normal CJK characters, not Western lookalikes. Folding them to '-' / '"'
        # corrupts Japanese node labels and makes Mermaid throw "Syntax error in
        # text". Mirrored in the frontend sanitizeMermaidSource (ws-content-renderer.js)
        # and pinned by the mermaid-sanitize CJK-safety specs on both sides.
        sanitized = sanitized.gsub(/[\u2010-\u2015\u2212\uFF0D]/, '-')
        sanitized = sanitized.gsub(/[\u2018\u2019\u2032\uFF07]/, "'")
        sanitized = sanitized.gsub(/[\u201C\u201D\u2033\uFF02]/, '"')
        sanitized = sanitized.gsub(/[\uFF0F]/, '/')
        sanitized = sanitized.gsub(/\[(.*?)\]/m) do |match|
          inner = match[1..-2]
          inner = inner.gsub(/\n\s*\n+/, "\n")
          inner = inner.strip.gsub(/\n\s*/, '<br/>')
          "[#{inner}]"
        end
        sanitized.lines.map { |line| line.rstrip }.reject(&:empty?).join("\n")
      end

      def run_full_validation(code, source: nil)
        puts "[DEBUG run_full_validation] Starting validation, source: #{source}" if ENV['DEBUG']
        result = if settings_inside?(code)
          build_validation_payload(valid: false, errors: [SETTINGS_INSIDE])
        elsif code.length > DIAGRAM_CHARS
          build_validation_payload(valid: false, errors: ['The diagram is too long to draw.'])
        end
        result ||= begin
          if source == :preview_tool
            # Static validation only: a preview tests rendering itself.
            puts "[DEBUG run_full_validation] Using static validation" if ENV['DEBUG']
            build_validation_payload(static_validation(code))
          else
            puts "[DEBUG run_full_validation] Attempting Selenium validation..." if ENV['DEBUG']
            actual_validation = validate_with_mermaid_cli(code)
            puts "[DEBUG run_full_validation] Selenium validation result: #{actual_validation.inspect}" if ENV['DEBUG']
            build_validation_payload(actual_validation)
          end
        rescue => e
          puts "[DEBUG run_full_validation] Selenium validation failed: #{e.message}, falling back to static validation" if ENV['DEBUG']
          build_validation_payload(static_validation(code))
        end

        result[:validated_code] = code

        unless result[:success]
          result[:workflow_status] = 'validation_failed' if result[:workflow_status] == 'validation_passed'
          result[:next_action] = 'revise_code' if result[:next_action] == 'request_preview'
        end

        puts "[DEBUG run_full_validation] Final result: success=#{result[:success]}, workflow_status=#{result[:workflow_status]}" if ENV['DEBUG']
        result
      end

      # Front matter or a %%{...}%% directive in the code: Mermaid's own
      # settings, which the work screen's drawing refuses too.
      def settings_inside?(code)
        code.match?(/\A\s*---/) || code.include?('%%{')
      end

      def escape_mermaid_code_for_html(code)
        return '' if code.nil?

        code.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;')
      end

      def validate_with_mermaid_cli(code)
        # Use Selenium to validate Mermaid diagram
        # Unique per call, so concurrent checks never share a file name
        # The page goes in the chat's capture folder; without a chat the check
        # is not run (the caller falls back to the static check).
        scratch = MonadicSharedTools::BrowserOwner.capture_dir
        raise StandardError, "There is no chat folder for the check" unless scratch

        html_filename = File.join(scratch, "mermaid_test_#{Time.now.to_i}_#{SecureRandom.hex(4)}.html")

        # Determine correct path based on environment
        shared_volume = Monadic::Utils::Environment.shared_volume

        html_path = File.join(shared_volume, html_filename)

        html_content = mermaid_page(code, error_box: true)

        # Write HTML file
        Monadic::Utils::SharedPathGuard.write_file!(html_path, html_content, strict: true)

        # Use Selenium to check for errors. The page's address is one argument
        # of a fixed script (MERMAID_CHECK); the command is not logged.
        command = ["python", "-c", MERMAID_CHECK, "file://#{File.join(Monadic::Utils::SharedPathGuard::CONTAINER_ROOT, html_filename)}"]

        # The check opens a browser session of its own: it takes a slot.
        result = begin
          MonadicSharedTools::BrowserOwner.with_job do
            # Run from the bundled scripts' folder: python -c puts its working
            # directory first on sys.path, and the shared folder is writable by
            # code a model runs.
            send_command(command: command, container: "python", chdir: "/monadic/scripts", log: false,
                         success_with_output: "Command has been executed with the following output:\n")
          end
        ensure
          remove_preview_page(html_filename)
        end

        puts "[DEBUG validate_with_mermaid_cli] Selenium result: #{result.inspect}" if ENV['DEBUG']

        # Check for Selenium connection errors (raise to trigger fallback)
        if result.is_a?(String) && result.include?("Failed to resolve 'monadic-chat-selenium-container'")
          raise StandardError, "Selenium container not accessible (running outside Docker network)"
        end

        # send_command returns a string, not a hash
        if result.is_a?(String)
          puts "[DEBUG validate_with_mermaid_cli] Result is String, checking for SUCCESS..." if ENV['DEBUG']
          if result.include?("SUCCESS")
            {
              valid: true,
              message: "Diagram validated successfully with Selenium and Mermaid.js"
            }
          else
            error_match = result.match(/ERROR: (.+)/)
            error_msg = error_match ? error_match[1] : "Unknown validation error"
            puts "[DEBUG validate_with_mermaid_cli] No SUCCESS or ERROR found. Returning validation failed." if ENV['DEBUG']
            puts "[DEBUG validate_with_mermaid_cli] Result preview: #{result[0..200]}" if ENV['DEBUG']
            {
              valid: false,
              errors: [error_msg]
            }
          end
        else
          puts "[DEBUG validate_with_mermaid_cli] Result is NOT a String: #{result.class}" if ENV['DEBUG']
          {
            valid: false,
            errors: ["Selenium validation failed: #{result}"]
          }
        end
      rescue StandardError => e
        raise e  # Re-raise to be caught by validate_mermaid_syntax
      end

      def static_validation(code)
        errors = []
        lines = code.strip.split("\n")

        # Check for diagram type declaration
        first_line = lines.first.strip
        valid_types = %w[graph flowchart sequenceDiagram classDiagram stateDiagram-v2 erDiagram
                         journey gantt pie quadrantChart requirementDiagram gitGraph C4Context
                         mindmap timeline sankey-beta xychart-beta block-beta packet-beta
                         kanban architecture-beta]

        unless valid_types.any? { |type| first_line.start_with?(type) }
          errors << "Missing or invalid diagram type declaration. Should start with one of: #{valid_types.join(', ')}"
        end

        # Special handling for sankey-beta
        if first_line == "sankey-beta"
          validate_sankey_syntax(lines[1..-1], errors)
        else
          validate_general_syntax(lines, errors)
        end

        # Check for balanced brackets
        check_balanced_brackets(code, errors)

        if errors.empty?
          { valid: true, message: "Static syntax validation passed" }
        else
          { valid: false, errors: errors }
        end
      end

      def validate_sankey_syntax(lines, errors)
        lines.each_with_index do |line, index|
          next if line.strip.empty? || line.strip.start_with?("%%")

          # Check for arrow notation in sankey (common error)
          if line.include?("-->") || line.include?("->")
            errors << "Line #{index + 2}: Sankey diagrams use CSV format (source,target,value), not arrow notation. Example: 'Japan,USA,300'"

            # Try to extract what they might have meant
            if match = line.match(/(\w+)(?:\[[^\]]+\])?\s*(\d+)?\s*-->\s*(\w+)(?:\[[^\]]+\])?/)
              source = match[1]
              value = match[2] || line[/\d+/] || "100"
              target = match[3]
              errors << "  Suggested fix: #{source},#{target},#{value}"
            end
          elsif !line.include?(",")
            errors << "Line #{index + 2}: Missing commas. Sankey format is: source,target,value"
          else
            # Check CSV format
            parts = line.split(",").map(&:strip)
            if parts.length != 3
              errors << "Line #{index + 2}: Should have exactly 3 comma-separated values: source,target,value. Found #{parts.length} values."
            elsif parts[2] && !parts[2].match?(/^\d+(\.\d+)?$/)
              errors << "Line #{index + 2}: Third value should be a number, got: '#{parts[2]}'"
            end
          end
        end
      end

      def validate_general_syntax(lines, errors)
        lines.each_with_index do |line, index|
          # Skip empty lines and comments
          next if line.strip.empty? || line.strip.start_with?("%%")

          # Check for tabs (should use spaces)
          if line.include?("\t")
            errors << "Line #{index + 1}: Use spaces instead of tabs for indentation"
          end

          # Check for unescaped brackets in labels
          if line =~ /[^\\][\[\]()]/ && line.include?(":")
            errors << "Line #{index + 1}: Brackets and parentheses in labels should be escaped with backslash"
          end
        end
      end

      def check_balanced_brackets(code, errors)
        # Remove escaped brackets and brackets in strings
        cleaned_code = code.gsub(/\\[\[\](){}]/, "").gsub(/"[^"]*"/, "")

        brackets = {
          "{" => "}",
          "[" => "]",
          "(" => ")"
        }

        stack = []
        cleaned_code.each_char do |char|
          if brackets.keys.include?(char)
            stack.push(char)
          elsif brackets.values.include?(char)
            expected = brackets.key(char)
            if stack.empty? || stack.pop != expected
              errors << "Unmatched closing bracket: #{char}"
              return
            end
          end
        end

        unless stack.empty?
          errors << "Unclosed brackets: #{stack.join(', ')}"
        end
      end

      def generate_quick_fixes(code, error)
        fixes = []
        error_str = error.to_s

        # Auto-fix suggestions based on error type
        if code.strip.start_with?("sankey-beta") && code.include?("-->")
          lines = code.split("\n")
          fixed_lines = lines.map do |line|
            if line.strip == "sankey-beta" || line.strip.empty? || line.strip.start_with?("%%")
              line
            else
              # Convert arrow notation to CSV
              # Pattern: source[Label] value --> target[Label]
              if match = line.match(/(\w+)(?:\[[^\]]+\])?\s*(\d+)?\s*-->\s*(\w+)(?:\[[^\]]+\])?/)
                source = match[1]
                value = match[2] || line[/\d+/] || "100"
                target = match[3]
                "#{source},#{target},#{value}"
              else
                line
              end
            end
          end

          fixes << {
            description: "Convert Sankey arrow notation to CSV format",
            fixed_code: fixed_lines.join("\n")
          }
        end

        if error_str.include?("tab")
          fixed_code = code.gsub("\t", "  ")
          fixes << {
            description: "Replace tabs with spaces",
            fixed_code: fixed_code
          }
        end

        fixes
      end
    end
  end
end
