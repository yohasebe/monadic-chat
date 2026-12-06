# frozen_string_literal: true

require 'cgi'
require 'json'
require 'timeout'

require_relative 'child_threads'

module MonadicSharedTools
  module ParallelPythonExecution
    include MonadicHelper

    MAX_PARALLEL_CODE_TASKS = 5
    DEFAULT_CODE_TIMEOUT = 60
    MAX_CODE_TIMEOUT = 180
    FORCE_STOP_DEPTH = 99_999  # Exceeds any MAX_FUNC_CALLS to prevent further tool calls

    # Execute multiple independent Python code snippets in parallel.
    # Each snippet runs via the existing run_code method in its own thread.
    # Results are collected and returned together.
    #
    # @param tasks [Array<Hash>] Array of {id:, code:, description:?} objects (max 5)
    # @param timeout [Integer, nil] Per-task timeout in seconds (default: 60, max: 180)
    # @param session [Hash, nil] Injected by process_functions
    # @param workbench [Monadic::Workbench::Caller, nil] The reply's chat
    #   (given by the server): in an app that keeps what its code makes in
    #   the chat's folder, each task runs in a run folder of its own there
    # @return [String] Formatted result for the model to present
    def parallel_run_code(tasks:, timeout: nil, session: nil, workbench: nil)
      # --- Input validation ---
      unless tasks.is_a?(Array) && !tasks.empty?
        return "ERROR: tasks parameter is required and must be a non-empty array"
      end

      if tasks.length > MAX_PARALLEL_CODE_TASKS
        return "ERROR: Maximum #{MAX_PARALLEL_CODE_TASKS} parallel code tasks allowed, got #{tasks.length}"
      end

      tasks.each_with_index do |task, i|
        unless task.is_a?(Hash) && task["id"] && task["code"]
          return "ERROR: Task at index #{i} must have 'id' and 'code' fields"
        end
      end

      # --- Configuration ---
      timeout_val = [(timeout || DEFAULT_CODE_TIMEOUT), MAX_CODE_TIMEOUT].min
      parent_ws_session_id = Thread.current[:websocket_session_id]

      # --- Initial progress ---
      task_labels = tasks.map { |t| t["description"] || t["id"] }
      send_code_progress(
        "Executing #{tasks.length} Python tasks in parallel...",
        parent_ws_session_id, task_labels, 0
      )

      # --- Parallel execution ---
      results = []
      results_mutex = Mutex.new
      completed_count = 0
      completed_mutex = Mutex.new

      # Started and waited for inside one begin, so stopping this reply at any
      # point (even while the threads are being started) stops every one.
      threads = []
      waited = false
      begin
        tasks.each do |task|
          MonadicSharedTools::ChildThreads.spawn(threads, task) do |t|
            Thread.current.report_on_exception = false
            begin
              output = Timeout.timeout(timeout_val) do
                run_code(code: t["code"], command: "python", extension: "py", session: session, workbench: workbench)
              end

              results_mutex.synchronize do
                results << { "id" => t["id"], "success" => true, "output" => output }
              end
            rescue Timeout::Error
              results_mutex.synchronize do
                results << { "id" => t["id"], "success" => false, "error" => "Timed out after #{timeout_val}s" }
              end
            rescue => e
              results_mutex.synchronize do
                results << { "id" => t["id"], "success" => false, "error" => e.message }
              end
            ensure
              # Not when stopped with the reply (Reset or Cancel): the page has moved on.
              unless Thread.current[:stopped_with_reply]
                completed_mutex.synchronize do
                  completed_count += 1
                  send_code_progress(
                    "Parallel code execution: #{completed_count}/#{tasks.length} completed",
                    parent_ws_session_id, task_labels, completed_count
                  )
                end
              end
            end
          end
        end

        # Wait for all threads (with buffer beyond per-task timeout)
        threads.each { |t| t.join(timeout_val + 10) }
        waited = true
      ensure
        # Hung ones, and all of them when this reply itself is stopped (Reset
        # or Cancel kills the thread running it): none goes on by itself.
        MonadicSharedTools::ChildThreads.stop(threads, quiet: !waited)
      end

      # Force-stop further tool calls after results are returned.
      session[:call_depth_per_turn] = FORCE_STOP_DEPTH if session

      # --- Collect images from Hash results ---
      all_images = []
      results.each do |r|
        output = r["output"]
        if output.is_a?(Hash)
          # run_code returned enriched result with _image
          r["output"] = output[:text] || output["text"] || output.to_s
          images = output[:_image] || output["_image"]
          all_images.concat(Array(images)) if images
        end
      end
      all_images.uniq!
      all_images = all_images.first(5)

      # --- Build result ---
      succeeded = results.count { |r| r["success"] }
      results_json = JSON.pretty_generate({
        "success" => true,
        "total_tasks" => tasks.length,
        "succeeded" => succeeded,
        "results" => results
      })

      result_text = <<~RESULT
        PARALLEL CODE EXECUTION COMPLETED. #{succeeded}/#{tasks.length} succeeded.

        Results:
        #{results_json}

        Present all results to the user. Files a task made are named in its output: say in one short line that they are on the work screen (the reply names the files itself, so do not write their names or paths).
        Do NOT call any more tools. Do NOT include <img> tags in your response.
      RESULT

      # Store gallery HTML for server-side injection (bypasses LLM filename hallucination)
      if all_images.any? && session
        gallery_html = all_images.map { |img|
          "<div class=\"generated_image\"><img src=\"/data/#{CGI.escapeHTML(img.to_s)}\" /></div>"
        }.join("\n")
        session[:tool_html_fragments] ||= []
        session[:tool_html_fragments] << gallery_html
      end

      # Return text only — no _image key to avoid vision injection loops.
      # Gallery HTML handles user-facing display.
      result_text
    end

    private

    # Send progress update to the WebSocket for temp card display.
    def send_code_progress(message, ws_session_id, task_labels, completed)
      return unless defined?(WebSocketHelper) && WebSocketHelper.respond_to?(:send_progress_fragment)

      fragment = {
        "type" => "wait",
        "content" => message,
        "source" => "ParallelCodeExecution",
        "step_progress" => {
          "mode" => "parallel",
          "current" => completed,
          "total" => task_labels.length,
          "steps" => task_labels
        }
      }
      WebSocketHelper.send_progress_fragment(fragment, ws_session_id)
    rescue StandardError
      # Progress reporting is best-effort; don't fail the execution
    end
  end
end
