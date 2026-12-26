# frozen_string_literal: true

module ErrorPatternDetector
  # Common error patterns that indicate system/environment issues rather than code issues
  SYSTEM_ERROR_PATTERNS = [
    # Font-related errors
    /findfont:.*Font family.*not found/i,
    /cannot find font/i,
    /font.*not available/i,
    /missing.*font/i,
    
    # Package/module errors
    /no module named/i,
    /modulenotfounderror/i,
    /importerror/i,
    
    # Permission errors
    /permission denied/i,
    /access denied/i,
    /operation not permitted/i,
    
    # Resource errors
    /out of memory/i,
    /disk full/i,
    /no space left/i,
    /cannot allocate memory/i,
    
    # Network errors
    /connection refused/i,
    /network unreachable/i,
    /timeout/i,
    
    # Matplotlib/plotting specific errors
    /backend.*not available/i,
    /cannot create figure/i,
    /failed to create.*window/i,
    /display.*not.*found/i,
    /DISPLAY.*not set/i,
    /cairo.*error/i,
    /agg.*error/i,
    
    # File I/O errors
    /cannot write file/i,
    /file.*locked/i,
    /read-only file system/i
  ].freeze
  
  # Track error patterns per session
  def self.initialize_session(session)
    session[:error_patterns] ||= {
      history: [],        # Array of { error: String, timestamp: Time, function: String }
      similar_count: 0,   # Count of similar consecutive errors
      last_pattern: nil   # Last detected error pattern
    }
  end
  
  def self.add_error(session, error_message, function_name)
    initialize_session(session)
    
    # Detect pattern for current error
    current_pattern = detect_pattern(error_message)
    
    # Check if this matches the last pattern before adding to history
    if current_pattern && current_pattern == session[:error_patterns][:last_pattern]
      # Same pattern as last error - increment count
      session[:error_patterns][:similar_count] += 1
    elsif current_pattern
      # New pattern detected - start counting from 0
      session[:error_patterns][:similar_count] = 0
      session[:error_patterns][:last_pattern] = current_pattern
    else
      # No pattern detected - reset
      session[:error_patterns][:similar_count] = 0
      session[:error_patterns][:last_pattern] = nil
    end
    
    # Add to history after checking pattern
    session[:error_patterns][:history] << {
      error: error_message,
      timestamp: Time.now,
      function: function_name
    }
    
    # Keep only last 10 errors
    if session[:error_patterns][:history].length > 10
      session[:error_patterns][:history].shift
    end
  end
  
  def self.should_stop_retrying?(session)
    return false unless session[:error_patterns]
    
    # Stop if we've seen 3 or more similar errors (similar_count starts at 0)
    # So after 3 errors: 0, 1, 2 - we should stop
    session[:error_patterns][:similar_count] >= 2
  end
  
  def self.get_error_suggestion(session)
    return nil unless session[:error_patterns][:last_pattern]
    
    pattern = session[:error_patterns][:last_pattern]
    
    case pattern
    when :font_error
      <<~MSG
        I'm encountering repeated font-related errors. This appears to be an environment issue.
        
        Suggestions:
        1. You can use a different plotting backend that doesn't require specific fonts
        2. Try using `plt.rcParams['font.family'] = 'DejaVu Sans'` or another available font
        3. Generate plots without text labels temporarily
        4. Contact your system administrator to install the missing fonts
        
        Would you like me to try one of these alternatives, or would you prefer to address the font issue first?
      MSG
    when :module_error
      <<~MSG
        I'm encountering repeated module import errors. The required packages may not be installed.

        Suggestions:
        1. Install the missing package using uv or pip:
           - `!uv pip install package_name` (recommended)
           - `!pip install package_name`
        2. Use alternative packages that are already installed
        3. Check the environment with the `check_environment` function

        What would you like me to do?
      MSG
    when :permission_error
      <<~MSG
        I'm encountering repeated permission errors. This appears to be a system configuration issue.
        
        This might be due to:
        1. File system permissions
        2. Docker container restrictions
        3. Security policies
        
        Please check your system configuration or contact your administrator.
      MSG
    when :resource_error
      <<~MSG
        I'm encountering repeated resource errors (memory/disk space).
        
        Suggestions:
        1. Try processing smaller datasets
        2. Free up system resources
        3. Restart the container
        
        Would you like me to try a different approach?
      MSG
    when :plotting_error
      <<~MSG
        I'm encountering repeated plotting/visualization errors. This may be due to the display backend configuration.
        
        Suggestions:
        1. Switch to a non-interactive backend: `plt.switch_backend('Agg')`
        2. Save plots without displaying: `plt.savefig('plot.png', bbox_inches='tight')`
        3. Use simpler plotting libraries or export data for external visualization
        4. Try reducing plot complexity (fewer data points, simpler styles)
        
        Would you like me to try one of these alternatives?
      MSG
    when :file_io_error
      <<~MSG
        I'm encountering repeated file I/O errors. This may be due to permissions or file system issues.
        
        Suggestions:
        1. Try saving to a different filename or location
        2. Check if the file is already open in another program
        3. Use a different file format (e.g., PNG instead of PDF)
        4. Save to memory buffer instead of file
        
        How would you like to proceed?
      MSG
    else
      <<~MSG
        I'm encountering repeated errors while executing this task.
        
        Recent errors:
        #{session[:error_patterns][:history].last(3).map { |e| "- #{e[:error].lines.first.strip}" }.join("\n")}
        
        Would you like me to:
        1. Try a different approach
        2. Break down the task into smaller steps
        3. Check the environment configuration
        
        Please let me know how you'd like to proceed.
      MSG
    end
  end
  
  # ─── Tool Call Cycle Detection ───
  # Tracks the sequence of tool calls and detects cyclic patterns that indicate
  # the model is stuck in a loop. Each entry stores the function name and an
  # `errored` flag (set later by mark_last_tool_errored when the tool returns
  # an error). A cycle is only declared when the recent window contains at
  # least one errored call, so legitimate iterative-refinement protocols (e.g.
  # AutoForge's generate→debug verify cycle, or coding agents alternating
  # write→test) where every call succeeds are not flagged as stuck loops.

  def self.record_tool_call(session, function_name)
    session[:tool_call_sequence] ||= []
    session[:tool_call_sequence] << { name: function_name.to_s, errored: false }
    # Keep only the most recent calls to limit memory
    session[:tool_call_sequence].shift if session[:tool_call_sequence].length > 20
  end

  # Mark the most recently recorded tool call as having errored. Called from
  # FunctionCallErrorHandler#handle_function_error after a tool returns an
  # error-shaped result. Safe to call even if the sequence is empty.
  def self.mark_last_tool_errored(session)
    seq = session[:tool_call_sequence]
    return unless seq && !seq.empty?
    last = seq.last
    if last.is_a?(Hash)
      last[:errored] = true
    else
      # Backward compat: upgrade legacy String entry to Hash form
      seq[-1] = { name: last.to_s, errored: true }
    end
  end

  # Attaches a call's arguments to its entry (the latest one of that name
  # without them), so that calls of one tool with different arguments, such
  # as listing one folder after another, are not taken for a cycle.
  def self.note_arguments(session, function_name, arguments)
    seq = session[:tool_call_sequence]
    return unless seq

    entry = seq.reverse_each.find { |e| e.is_a?(Hash) && e[:name] == function_name.to_s && !e.key?(:args) }
    entry[:args] = canonical(arguments) if entry
  end

  # Return the function name for a sequence entry, accepting either Hash
  # form (current) or String form (legacy / direct array assignment).
  def self.entry_name(entry)
    entry.is_a?(Hash) ? entry[:name] : entry.to_s
  end

  # What two entries must share to count as the same call: the name, and the
  # arguments where they were noted.
  def self.entry_key(entry)
    entry.is_a?(Hash) && entry.key?(:args) ? [entry[:name], entry[:args]] : entry_name(entry)
  end

  # Return whether a sequence entry was marked as errored.
  def self.entry_errored?(entry)
    entry.is_a?(Hash) ? !!entry[:errored] : false
  end

  # Detect cyclic tool call patterns in the recent sequence.
  # Returns the detected cycle (Array of function names) or nil.
  #
  # Hybrid threshold strategy:
  # - When any recent call in the window errored, use the strict repetition
  #   count (3 for multi-tool cycles, 5 for single-tool): this is the
  #   classical "stuck retrying the same failing operation" pattern.
  # - When all recent calls succeeded, use a more permissive repetition
  #   count (5 for multi-tool cycles, 8 for single-tool). This lets
  #   iterative-refinement protocols (AutoForge's generate→debug verify loop,
  #   coding agents alternating write→test) run for a while, but still
  #   provides a ceiling that catches models that keep succeeding without
  #   declaring done.
  def self.detect_tool_call_cycle(session)
    seq = session[:tool_call_sequence]
    return nil unless seq && seq.length >= 4

    [1, 2, 3].each do |cycle_len|
      strict_reps     = cycle_len == 1 ? 5 : 3
      permissive_reps = cycle_len == 1 ? 8 : 5

      permissive_needed = cycle_len * permissive_reps
      strict_needed     = cycle_len * strict_reps

      # Try permissive window first (larger). If it matches, we've hit the
      # all-success ceiling and should stop regardless of errors.
      if seq.length >= permissive_needed
        recent = seq.last(permissive_needed)
        keys   = recent.map { |e| entry_key(e) }
        if keys.each_slice(cycle_len).all? { |slice| slice == keys.first(cycle_len) }
          return recent.first(cycle_len).map { |e| entry_name(e) }
        end
      end

      # Strict window: smaller, requires ≥1 errored call to fire.
      next if seq.length < strict_needed
      recent = seq.last(strict_needed)
      keys   = recent.map { |e| entry_key(e) }
      next unless keys.each_slice(cycle_len).all? { |slice| slice == keys.first(cycle_len) }
      next unless recent.any? { |e| entry_errored?(e) }

      return recent.first(cycle_len).map { |e| entry_name(e) }
    end

    nil
  end

  def self.tool_call_cycle_detected?(session)
    !detect_tool_call_cycle(session).nil?
  end

  def self.reset_tool_tracking(session)
    session[:tool_call_sequence] = []
  end

  # The same call again: a tool called with the same arguments is not run a
  # third time while the turn makes no call it has not made before. Returns
  # what the model is told in place of a result, or nil when the call runs.
  REPEAT_LIMIT = 3

  def self.repeat_refusal(session, function_name, arguments)
    return nil unless session.respond_to?(:[]=)

    state = (session[:tool_call_repeats] ||= { seen: {}, counts: Hash.new(0) })
    signature = [function_name.to_s, canonical(arguments)]
    unless state[:seen][signature]
      state[:seen][signature] = true
      state[:counts].clear
    end
    return nil if (state[:counts][signature] += 1) < REPEAT_LIMIT

    "❌ `#{function_name}` was already called #{REPEAT_LIMIT - 1} times in this reply with the same arguments, " \
      "and nothing new was done in between, so it was not run again. " \
      "Use the results you have and write your answer."
  end

  # Arguments in one form whatever the order or the kind of their keys.
  def self.canonical(value)
    case value
    when Hash then value.map { |k, v| [k.to_s, canonical(v)] }.sort_by(&:first)
    when Array then value.map { |v| canonical(v) }
    else value
    end
  end

  # A new user turn: the tool calls and errors of the turn before are not
  # counted toward a cycle or a repeated error, and a turn stopped for one
  # does not stop this one.
  def self.begin_turn(session)
    reset_tool_tracking(session)
    if session.respond_to?(:delete)
      session.delete(:tool_call_repeats)
      session.delete(:error_patterns)
    end
    params = session[:parameters]
    params.delete("stop_retrying") if params.respond_to?(:delete)
  end

  # What a reply stopped by its tools says, in the language of the interface:
  # they were called round and round (cycle), or kept failing (errors).
  STOPPED = {
    "en" => { cycle: "The same tools were called again and again (%{tools}), so the reply was stopped. Say what you need, and another way can be tried.",
              errors: "The same error came back several times, so the reply was stopped. Say how to go on, or ask for another way." },
    "ja" => { cycle: "同じツールの呼び出しが繰り返されたため（%{tools}）、返答を止めました。必要なことを伝えると、別の方法を試します。",
              errors: "同じエラーが続いたため、返答を止めました。どう進めるかを伝えるか、別の方法を頼んでください。" },
    "zh" => { cycle: "同样的工具被反复调用（%{tools}），因此已停止回复。请说明您的需求，可以换一种方法。",
              errors: "同样的错误多次出现，因此已停止回复。请说明如何继续，或要求换一种方法。" },
    "ko" => { cycle: "같은 도구가 반복해서 호출되어(%{tools}) 답변을 중지했습니다. 필요한 내용을 알려 주시면 다른 방법을 시도합니다.",
              errors: "같은 오류가 여러 번 발생하여 답변을 중지했습니다. 어떻게 진행할지 알려 주시거나 다른 방법을 요청해 주세요." },
    "es" => { cycle: "Se llamó una y otra vez a las mismas herramientas (%{tools}), por lo que se detuvo la respuesta. Diga qué necesita y se probará otra forma.",
              errors: "El mismo error se repitió varias veces, por lo que se detuvo la respuesta. Diga cómo continuar o pida otra forma." },
    "fr" => { cycle: "Les mêmes outils ont été appelés en boucle (%{tools}), la réponse a donc été arrêtée. Dites ce dont vous avez besoin et une autre méthode sera essayée.",
              errors: "La même erreur est revenue plusieurs fois, la réponse a donc été arrêtée. Dites comment continuer ou demandez une autre méthode." },
    "de" => { cycle: "Dieselben Werkzeuge wurden immer wieder aufgerufen (%{tools}), daher wurde die Antwort beendet. Sagen Sie, was Sie brauchen, dann wird ein anderer Weg versucht.",
              errors: "Derselbe Fehler trat mehrmals auf, daher wurde die Antwort beendet. Sagen Sie, wie es weitergehen soll, oder bitten Sie um einen anderen Weg." }
  }.freeze

  def self.stopped_message(session)
    said = STOPPED[(session[:parameters] || {})["ui_language"].to_s] || STOPPED["en"]
    cycle = detect_tool_call_cycle(session)
    cycle ? format(said[:cycle], tools: cycle.join(" → ")) : said[:errors]
  end

  private

  def self.similar_to_recent?(session, error_message)
    return false if session[:error_patterns][:history].empty?
    
    # Get last 3 errors
    recent_errors = session[:error_patterns][:history].last(3).map { |e| e[:error] }
    
    # Check if error matches any system error pattern
    pattern = detect_pattern(error_message)
    return false unless pattern
    
    # Check if recent errors have the same pattern
    recent_errors.any? { |e| detect_pattern(e) == pattern }
  end
  
  def self.detect_pattern(error_message)
    return nil unless error_message
    
    error_lower = error_message.downcase
    
    # Check font errors
    if error_lower.include?('font') || error_lower.include?('findfont')
      return :font_error
    end
    
    # Check module errors
    if error_lower.include?('no module named') || error_lower.include?('modulenotfounderror')
      return :module_error
    end
    
    # Check permission errors
    if error_lower.include?('permission denied') || error_lower.include?('access denied')
      return :permission_error
    end
    
    # Check resource errors
    if error_lower.include?('out of memory') || error_lower.include?('disk full') || error_lower.include?('cannot allocate memory')
      return :resource_error
    end
    
    # Check plotting-specific errors
    if error_lower.include?('backend') || error_lower.include?('display') || 
       error_lower.include?('cairo') || error_lower.include?('agg') ||
       error_lower.include?('figure') || error_lower.include?('window')
      return :plotting_error
    end
    
    # Check file I/O errors
    if error_lower.include?('cannot write') || error_lower.include?('file locked') || 
       error_lower.include?('read-only')
      return :file_io_error
    end
    
    # Check for any system error pattern
    SYSTEM_ERROR_PATTERNS.each_with_index do |pattern, index|
      return "system_error_#{index}".to_sym if pattern =~ error_message
    end

    # Catch-all: any unrecognized error still counts as a generic error.
    # This prevents infinite loops when the same tool keeps returning
    # errors that don't match specific patterns.
    :generic_error
  end
end