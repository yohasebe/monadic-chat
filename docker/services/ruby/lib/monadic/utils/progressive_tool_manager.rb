# frozen_string_literal: true

require "set"
require_relative "app_names"
require_relative "../library/in_chats"
require_relative "../web_search_setting"
require_relative "../wikipedia_setting"
require_relative "../second_opinion"
require_relative "../only_tools"
require_relative "../shared_tools/tavily_definitions"
require_relative "privacy/taint"
require_relative "../workbench/desk"
require_relative "../workbench/caller"
require_relative "../code_run_consent"
require_relative "../shared_tools/past_chats"

module Monadic
  module Utils
    module ProgressiveToolManager
      module_function

      REQUEST_TOOL_REGEX = /request_tool\(\s*["']([\w\-\.:]+)["']\s*\)/i

      # Tool groups governed by an explicit Web UI toggle rather than by dynamic
      # unlocking. When the toggle is off, these stay fully hidden — absent from
      # the tool set, the skill menu, and unlockable set — so a UI-disabled
      # capability is never acquired through the dynamic skill system.
      WEBSEARCH_GROUP = "web_search_tools"

      # The Library's group follows the setting (Library::InChats.on?):
      # shown without unlocking while it allows them, hidden and not
      # unlockable otherwise.
      LIBRARY_GROUP = "library_search"
      # Tools of the group, however the app imported them (conditional or always).
      LIBRARY_TOOL_NAMES = %w[library_search library_list].freeze

      # The shared tool groups that write to a sink (Privacy::Taint): not
      # offered in a chat the sink does not take.
      SINK_TOOL_GROUPS = {
        file_operations: :files,
        python_execution: :code_run,
        parallel_python_execution: :code_run,
        notebooks: :code_run,
        workbench: :work_screen,
        documents: :work_screen,
        second_opinion: :second_opinion,
        browser: :work_screen,
        media: :work_screen,
        drawio: :work_screen,
        mermaid: :work_screen,
        syntax_tree: :work_screen,
        tikz: :work_screen,
        music_features: :work_screen,
        music_examples: :work_screen,
        backing_track: :work_screen,
        music_critique: :work_screen,
        image_creation: :work_screen,
        image_creation_xai: :work_screen,
        image_creation_meta: :work_screen,
        image_creation_gemini: :work_screen,
        speech_file: :work_screen,
        video_creation_gemini: :work_screen,
        video_creation_xai: :work_screen,
        video_creation_meta: :work_screen,
        music_creation_gemini: :work_screen
      }.freeze

      # The tools of the work screen's browser, offered only where the
      # work screen is (WorkScreen.available?: the server runs in its
      # container).
      BROWSER_GROUP = :browser

      # The Wikipedia tools follow the setting (WikipediaSetting.on?).
      WIKIPEDIA_GROUP = :wikipedia

      # The TikZ tool needs LaTeX in the Python container
      # (MonadicSharedTools::Tikz.installed?).
      TIKZ_GROUP = :tikz

      # Measuring music needs the Music Analysis package there
      # (Monadic::Utils::MusicFeatures.package_enabled?).
      MUSIC_FEATURES_GROUP = :music_features

      # The tools not offered to the chat of session in app (an APPS key;
      # the session's app when not given): those of the groups whose sink
      # the chat does not take, the Wikipedia tools while the setting is
      # off, the tools the app's desk does not offer (Workbench::Desk), and
      # the second opinion tools its setting, the providers with a key and
      # the turn leave out (SecondOpinion.closed_tool_names), the browser's
      # tools where there is no work screen, and the media analysis while
      # the chat's provider cannot run it
      # (MonadicSharedTools::Media.closed_tool_names), and the TikZ tool
      # while the Python container has no LaTeX, and the music measuring
      # tool while it has no Music Analysis package, and the tools of a
      # behavior the app offers and the message does not choose
      # (Monadic::Behaviors.closed_tool_names), and every tool an app that
      # names its tools does not name (Monadic::OnlyTools.closed_tool_names).
      # The one set the tool list, a live conversation's tools and dispatch
      # all read.
      def closed_tool_names(session, app: nil)
        groups = SINK_TOOL_GROUPS.reject { |_, sink| Monadic::Utils::Privacy::Taint.allows?(session, sink) }.keys
        groups << WIKIPEDIA_GROUP unless Monadic::WikipediaSetting.on?
        groups << BROWSER_GROUP unless work_screen_available?
        require_relative "../shared_tools/tikz"
        groups << TIKZ_GROUP unless MonadicSharedTools::Tikz.installed?
        require_relative "music_features"
        groups << MUSIC_FEATURES_GROUP unless Monadic::Utils::MusicFeatures.package_enabled?
        desk = app ? Monadic::Workbench::Desk.for_app(app) : Monadic::Workbench::Desk.for_session(session)
        closed = Monadic::Workbench::Desk.closed_tool_names(desk)
        closed.merge(Monadic::SecondOpinion.closed_tool_names(session, app))
        require_relative "../shared_tools/media"
        closed.merge(MonadicSharedTools::Media.closed_tool_names(session, app))
        require_relative "../behaviors"
        closed.merge(Monadic::Behaviors.closed_tool_names(session, app))
        closed.merge(Monadic::OnlyTools.closed_tool_names(session, app))
        return closed if groups.empty?

        require_relative "../shared_tools/registry"
        groups.each_with_object(closed) do |group, names|
          MonadicSharedTools::Registry::TOOL_GROUPS.fetch(group)[:tools].each { |tool| names << tool[:name].to_s }
        end
      end

      # The tools that run code which the app offers on request, while the
      # chat is not allowed to run code (CodeRunConsent). app: the app's
      # name (APPS key), or the app of session's chat.
      def unallowed_run_tool_names(session, app: nil)
        return Set.new if code_run_allowed?(session)

        app ||= Monadic::OnlyTools.app_of(session)
        settings = app && Monadic::OnlyTools.settings_of(app)
        metadata = settings && (settings[:progressive_tools] || settings["progressive_tools"])
        metadata.is_a?(Hash) ? consent_tool_names(deep_symbolize(metadata)) : Set.new
      end

      # The tools left out of what is sent to the model, and refused when
      # called, however the list was made: those closed for the chat
      # (closed_tool_names), the tools that run code the chat is not
      # allowed (unallowed_run_tool_names), and those of the past chats
      # (PastChats.withheld_names). closed_tool_names alone says
      # what the app may offer at all, and so may still ask for. sts: for a
      # live voice session's own tools (live_code_run_names).
      def withheld_tool_names(session, app: nil, sts: false)
        closed = closed_tool_names(session, app: app)
        names = closed.dup.merge(unallowed_run_tool_names(session, app: app)).merge(MonadicSharedTools::PastChats.withheld_names(session))
        sts ? names.merge(live_code_run_names(session, closed)) : names
      end

      # A live voice session runs code with its own run_code, whatever its
      # app: given in a chat the user allowed to run code
      # (CodeRunConsent), and ask_to_run_code, which asks the user, in one
      # that may be allowed; neither in a chat that may not, nor where
      # run_code is closed (closed: closed_tool_names).
      LIVE_RUN = "run_code"
      LIVE_ASK = "ask_to_run_code"

      def live_code_run_names(session, closed)
        chat_id = session.respond_to?(:[]) ? session[Monadic::Workspace::Chats::SESSION_KEY] : nil
        return Set[LIVE_RUN, LIVE_ASK] if closed.include?(LIVE_RUN) || !CodeRunConsent.allowable?(chat_id)

        CodeRunConsent.allowed?(chat_id) ? Set[LIVE_ASK] : Set[LIVE_RUN]
      end

      def work_screen_available?
        defined?(Monadic::WorkScreen) && Monadic::WorkScreen.respond_to?(:available?) && Monadic::WorkScreen.available?
      end

      def drop_closed_tools(tools, session, app: nil)
        closed = withheld_tool_names(session, app: app)
        closed.empty? ? tools : tools.reject { |t| closed.include?(extract_tool_name(t).to_s) }
      end

      # The Library's tools are offered while the setting allows them
      # (Library::InChats.on?), in every chat.
      def library_offered?(_session)
        Monadic::Library::InChats.on?
      end

      # Whether the search tools stay hidden: unless the setting allows web
      # search and, while a message is answered, the message's settings say
      # the AI may search (else the chat's app says it searches). A caller
      # with no chat (no parameters, e.g. an MCP agent that names its own
      # tools) is left to the setting.
      def websearch_disabled?(session)
        return true unless Monadic::WebSearchSetting.on?

        params = session.respond_to?(:[]) ? session[:parameters] : nil
        return false unless params.respond_to?(:[])

        turn = defined?(Monadic::Workspace::RequestContext) && Monadic::Workspace::RequestContext.current&.settings_for(params)
        return turn.websearch != true if turn

        !Monadic::WebSearchSetting.app_allows?(params["app_name"] || params[:app_name])
      end

      # The Library's tools are visible exactly while the setting allows them:
      # added back from `all_tools` when it does, removed when it does not.
      def apply_library_setting(tools, all_tools, session, conditional_names)
        names = Set.new(LIBRARY_TOOL_NAMES) | Set.new(conditional_names)
        kb = ->(t) { names.include?(extract_tool_name(t).to_s) }
        if library_offered?(session)
          tools + all_tools.select { |t| kb.call(t) && !tools.include?(t) }
        else
          tools.reject { |t| kb.call(t) }
        end
      end

      # The tools of the code-run groups (CodeRunConsent::GROUPS) this app
      # offers on request: they open only in a chat the user allowed.
      def consent_tool_names(metadata)
        CodeRunConsent::GROUPS.each_with_object(Set.new) { |group, set| set.merge(group_tool_names(metadata, group)) }
      end

      def code_run_allowed?(session)
        session.respond_to?(:[]) && CodeRunConsent.allowed?(session[Monadic::Workspace::Chats::SESSION_KEY])
      end

      # Names of the tools that belong to `group` in this app's progressive
      # metadata (resolved via each conditional entry's unlock tool_request, or
      # the entry name for single-tool groups).
      def group_tool_names(metadata, group)
        group = group.to_s
        Array(metadata[:conditional]).each_with_object(Set.new) do |entry, set|
          entry = deep_symbolize(entry) if entry.is_a?(Hash)
          next unless entry.is_a?(Hash)
          name = entry[:name].to_s
          next if name.empty?

          keys = Array(entry[:unlock_conditions]).filter_map do |c|
            c = deep_symbolize(c) if c.is_a?(Hash)
            c.is_a?(Hash) ? c[:tool_request]&.to_s : nil
          end
          keys << name if keys.empty?
          set << name if keys.include?(group)
        end
      end

      def visible_tools(app_name:, session:, app_settings:, default_tools:)
        # Early return if session or app_settings doesn't support Hash-like operations
        # Note: session can be Rack::Session::Abstract::SessionHash, which is Hash-like but not a Hash subclass
        return default_tools unless session.respond_to?(:[]) && session.respond_to?(:[]=) && app_settings.is_a?(Hash)

        return default_tools unless default_tools.is_a?(Array)

        metadata = app_settings["progressive_tools"] || app_settings[:progressive_tools]
        unless metadata.is_a?(Hash)
          return drop_closed_tools(apply_library_setting(default_tools, default_tools, session, Set.new), session, app: app_name)
        end

        metadata = deep_symbolize(metadata)
        tools_array = default_tools.dup

        state = ensure_state(session, app_name)
        scan_for_unlock_requests(session, app_name, metadata, state)
        apply_event_unlocks(metadata, state)

        allowed_names = Set.new(Array(metadata[:always_visible]).map(&:to_s))
        allowed_names.merge(state[:unlocked])
        # The tools that run code, offered on request: open in a chat the
        # user allowed, and in no other, whatever was unlocked before.
        asking = consent_tool_names(metadata)
        code_run_allowed?(session) ? allowed_names.merge(asking) : allowed_names.subtract(asking)

        # Track names defined in metadata so we only filter those
        defined_names = Set.new(Array(metadata[:all_tool_names]).map(&:to_s))

        filtered = tools_array.select do |tool|
          name = extract_tool_name(tool)
          next true unless name

          name_str = name.to_s
          decision = if defined_names.include?(name_str)
            allowed_names.include?(name_str)
          else
            true
          end

          decision
        end

        # Honor the Web Search UI toggle: when it is explicitly off, drop the
        # web-search tools even if a prior turn unlocked them or the app always
        # imports them.
        if websearch_disabled?(session)
          ws_names = group_tool_names(metadata, WEBSEARCH_GROUP)
          filtered = filtered.reject { |t| ws_names.include?(extract_tool_name(t).to_s) } unless ws_names.empty?
        end

        filtered = apply_library_setting(filtered, tools_array, session, group_tool_names(metadata, LIBRARY_GROUP))

        drop_closed_tools(filtered, session, app: app_name)
      end

      def capture_tool_requests(session:, app_name:, app_settings:, text:)
        # Note: session can be Rack::Session::Abstract::SessionHash, which is Hash-like but not a Hash subclass
        return unless session.respond_to?(:[]) && session.respond_to?(:[]=) && app_settings.is_a?(Hash)

        metadata = app_settings["progressive_tools"] || app_settings[:progressive_tools]
        return unless metadata.is_a?(Hash)

        content = text.to_s
        return if content.empty?

        metadata = deep_symbolize(metadata)
        state = ensure_state(session, app_name)

        content.scan(REQUEST_TOOL_REGEX) do |match|
          unlock!(state, unlock_targets(session, app_name, metadata, Array(match).first))
        end
      end

      def trigger_event(session:, app_name:, event:)
        # Note: session can be Rack::Session::Abstract::SessionHash, which is Hash-like but not a Hash subclass
        return unless session.respond_to?(:[]) && session.respond_to?(:[]=)

        state = ensure_state(session, app_name)
        event_name = event.to_s
        state[:triggered_events] << event_name unless state[:triggered_events].include?(event_name)
      end

      def unlock_tool(session:, app_name:, tool_name:)
        # Note: session can be Rack::Session::Abstract::SessionHash, which is Hash-like but not a Hash subclass
        return unless session.respond_to?(:[]) && session.respond_to?(:[]=)

        state = ensure_state(session, app_name)
        tool = tool_name.to_s
        state[:unlocked] << tool unless state[:unlocked].include?(tool)
      end

      def unlocked?(session:, app_name:, tool_name:)
        # Note: session can be Rack::Session::Abstract::SessionHash, which is Hash-like but not a Hash subclass
        return false unless session.respond_to?(:[]) && session.respond_to?(:[]=)

        state = ensure_state(session, app_name)
        state[:unlocked].include?(tool_name.to_s)
      end

      # Unlock every tool associated with a request key. The key may be a tool
      # group name (unlocks the whole bundle) or an individual conditional tool
      # name (unlocks just that tool). Returns the list of newly unlocked tool
      # names (empty if the key was unknown or everything was already unlocked).
      def unlock_request(session:, app_name:, app_settings:, request_key:)
        return [] unless session.respond_to?(:[]) && session.respond_to?(:[]=)

        metadata = app_settings["progressive_tools"] || app_settings[:progressive_tools] if app_settings.is_a?(Hash)
        return [] unless metadata.is_a?(Hash)

        metadata = deep_symbolize(metadata)
        unlock!(ensure_state(session, app_name), unlock_targets(session, app_name, metadata, request_key))
      end

      # The tools a request for key (a group name or a conditional tool's
      # name) may unlock now, however the request came (a request_tool call,
      # or request_tool(...) written in a reply or a kept message): none of
      # a group its setting governs (web search while it is off, the
      # Library always), and none closed for this chat (closed_tool_names).
      def unlock_targets(session, app_name, metadata, request_key)
        key = request_key.to_s

        # Refuse to unlock a UI-toggle-gated group (web search) while its toggle
        # is off, so the model cannot acquire it through request_tool.
        if websearch_disabled?(session) &&
           (key == WEBSEARCH_GROUP || group_tool_names(metadata, WEBSEARCH_GROUP).include?(key))
          return []
        end

        # The Library's group follows the setting, not request_tool.
        return [] if key == LIBRARY_GROUP || group_tool_names(metadata, LIBRARY_GROUP).include?(key)

        conditional_names = Array(metadata[:conditional]).filter_map do |entry|
          entry.is_a?(Hash) ? deep_symbolize(entry)[:name].to_s : nil
        end
        targets = Array(extract_unlockable(metadata)[key]).dup
        targets << key if conditional_names.include?(key)
        # The tools that run code open when the user allows them
        # (CodeRunConsent), not on a request.
        targets -= consent_tool_names(metadata).to_a unless code_run_allowed?(session)
        # A tool closed for this chat is not unlocked.
        targets.uniq - closed_tool_names(session, app: app_name).to_a
      end

      private_class_method :unlock_targets

      # Marks names unlocked in state; those that were not already.
      def unlock!(state, names)
        names.each_with_object([]) do |tool_name, newly|
          next if state[:unlocked].include?(tool_name)

          state[:unlocked] << tool_name
          newly << tool_name
        end
      end
      private_class_method :unlock!

      # Execute the request_tool meta-tool for any provider. request_tool has no
      # Ruby method: it exists only to let the model unlock a skill (group or
      # single tool). Reads the requested key from the tool arguments (symbol or
      # string keyed), unlocks it, logs, and returns a confirmation string to feed
      # back as the tool result. Providers call this instead of dispatching
      # request_tool to APPS[app].send.
      def handle_request_tool(session:, app_name:, app_settings:, argument_hash:)
        args = argument_hash.is_a?(Hash) ? argument_hash : {}
        requested = (args[:tool_name] || args["tool_name"] || args[:name] || args["name"]).to_s
        return code_run_offer(session) if asks_to_run?(session, app_name, app_settings, requested)

        unlocked = unlock_request(
          session: session, app_name: app_name, app_settings: app_settings, request_key: requested
        )
        if defined?(Monadic::Utils::ExtraLogger)
          Monadic::Utils::ExtraLogger.log { "[PTD] request_tool(#{requested.inspect}) -> unlocked #{unlocked.size} tool(s): #{unlocked.inspect}" }
        end
        if unlocked.any?
          # Tell the frontend so live UI (the Workflow Viewer) can reflect the
          # session's newly widened tool set immediately. Prefer the requesting
          # session's own connection (unlocks are per-session state; in server
          # mode other users must not receive them), falling back to broadcast
          # only in single-user contexts where no session id is known.
          begin
            payload = {
              "type" => "tool_unlocked", "app" => app_name.to_s, "tools" => unlocked
            }.to_json
            ws_sid = Thread.current[:websocket_session_id]
            if ws_sid && defined?(WebSocketHelper) && WebSocketHelper.respond_to?(:send_to_session)
              WebSocketHelper.send_to_session(payload, ws_sid)
            elsif defined?(WebSocketHelper) && WebSocketHelper.respond_to?(:broadcast_to_all)
              WebSocketHelper.broadcast_to_all(payload)
            end
          rescue StandardError
            # Never fail the unlock because a notification could not be sent.
          end
          "Unlocked: #{unlocked.join(', ')}. These tools are now available — call them as needed."
        elsif requested.empty?
          "No skill name provided. Call request_tool with the name of the skill to unlock."
        elsif (requested.match?(/web|tavily/i) || Monadic::SharedTools::TavilyDefinitions.web_search_tool?(requested)) &&
              websearch_disabled?(session)
          "Web search is off for this chat (in Settings, or not used by this app). Answer without it, " \
            "and say so when the question needs current information."
        else
          "Nothing to unlock for '#{requested}' (already available, or not a known skill)."
        end
      end

      # Whether a request for key (a group or a tool) is for tools that run
      # code which this app offers on request, in a chat the user has not
      # allowed, and which are not closed for it.
      def asks_to_run?(session, app_name, app_settings, key)
        metadata = app_settings["progressive_tools"] || app_settings[:progressive_tools] if app_settings.is_a?(Hash)
        return false unless metadata.is_a?(Hash) && session.respond_to?(:[])

        asking = consent_tool_names(deep_symbolize(metadata))
        return false unless CodeRunConsent::GROUPS.include?(key) || asking.include?(key)
        return false if code_run_allowed?(session)

        (asking.to_a - closed_tool_names(session, app: app_name).to_a).any?
      end
      private_class_method :asks_to_run?

      # The tool result for a request to run code that the user is asked
      # to allow: the offer is made for the turn (CodeRunConsent.offer).
      def code_run_offer(session)
        if CodeRunConsent.offer(Monadic::Workbench::Caller.current(session))
          "Running code and commands in this chat needs the user's agreement: a button to allow it is shown " \
            "under your reply. Say in a sentence or two what you would run and why, and end your reply there. " \
            "Do not run code, and do not give results as if it had run."
        else
          "Running code and commands in this chat needs the user's agreement, which cannot be asked now. " \
            "Answer without running code."
        end
      end
      private_class_method :code_run_offer

      # Build a menu of skills (tool groups) that are still locked for this
      # session, so the model can discover what it may request. Returns a list of
      # human-readable hint strings (one per still-locked group). This is the
      # "progressive disclosure" surface: the model sees names/descriptions of
      # capabilities without their full schemas until it requests them.
      def skill_menu(app_settings:, session:, app_name:)
        return [] unless app_settings.is_a?(Hash)

        metadata = app_settings["progressive_tools"] || app_settings[:progressive_tools]
        return [] unless metadata.is_a?(Hash)

        metadata = deep_symbolize(metadata)
        state = ensure_state(session, app_name)
        unlocked = Set.new(Array(state[:unlocked]).map(&:to_s))
        # The tools that run code are open as the chat is allowed, whatever
        # was unlocked before.
        asking = consent_tool_names(metadata)
        code_run_allowed?(session) ? unlocked.merge(asking) : unlocked.subtract(asking)

        groups = {}
        Array(metadata[:conditional]).each do |entry|
          next unless entry.is_a?(Hash)
          entry = deep_symbolize(entry)
          name = entry[:name].to_s
          next if name.empty?

          key = nil
          Array(entry[:unlock_conditions]).each do |condition|
            next unless condition.is_a?(Hash)
            condition = deep_symbolize(condition)
            key ||= condition[:tool_request].to_s if condition[:tool_request]
          end
          key ||= name

          group = (groups[key] ||= { hint: nil, names: [] })
          hint = entry[:unlock_hint].to_s
          group[:hint] = hint unless hint.empty?
          group[:names] << name
        end

        websearch_off = websearch_disabled?(session)
        closed = closed_tool_names(session, app: app_name)

        lines = []
        groups.each do |key, group|
          # Listed while a tool of the group can still be unlocked: not yet
          # unlocked, and not closed for this chat.
          next if group[:names].all? { |n| unlocked.include?(n) || closed.include?(n) }
          # Don't advertise a UI-toggle-gated group (web search) while its
          # toggle is off — the model must not be told to request it.
          next if websearch_off && key.to_s == WEBSEARCH_GROUP
          # The Library's group follows the setting and is never requested.
          next if key.to_s == LIBRARY_GROUP
          hint = group[:hint].to_s
          # Every menu line MUST tell the model to unlock via request_tool with
          # the group key. A hint that says "Call <skill> ..." (without
          # request_tool) leads strict models to call the still-locked skill
          # directly, which some providers reject (e.g. Cohere 422
          # "invalid tool generation"). If the hint doesn't already reference
          # request_tool, prefix the explicit call so the syntax is unambiguous.
          lines << if hint.empty?
                     "Call request_tool(\"#{key}\") to unlock this skill."
                   elsif hint.include?("request_tool")
                     hint
                   else
                     "Call request_tool(\"#{key}\") to unlock: #{hint}"
                   end
        end
        lines
      end

      # Return a copy of a provider-formatted tools array in which request_tool's
      # description is augmented with the current skill menu. Non-destructive:
      # the shared app settings tools are never mutated. If nothing is locked (or
      # request_tool is absent), the array is returned unchanged.
      def annotate_request_tool(tools:, app_settings:, session:, app_name:)
        return tools unless tools.is_a?(Array)

        lines = skill_menu(app_settings: app_settings, session: session, app_name: app_name)
        return tools if lines.empty?

        menu = "\n\nAdditional skills are available but currently locked. " \
               "When the conversation calls for one, unlock it by calling this tool " \
               "with the matching skill name. Available skills:\n" +
               lines.map { |line| "- #{line}" }.join("\n")

        tools.map do |tool|
          name = extract_tool_name(tool)
          next tool unless name.to_s == "request_tool"
          annotate_tool_description(tool, menu)
        end
      end

      def annotate_tool_description(tool, suffix)
        return tool unless tool.is_a?(Hash)

        copy = deep_dup(tool)
        if copy["function"].is_a?(Hash)
          copy["function"]["description"] = "#{copy["function"]["description"]}#{suffix}"
        elsif copy[:function].is_a?(Hash)
          copy[:function][:description] = "#{copy[:function][:description]}#{suffix}"
        elsif copy.key?("description")
          copy["description"] = "#{copy["description"]}#{suffix}"
        elsif copy.key?(:description)
          copy[:description] = "#{copy[:description]}#{suffix}"
        end
        copy
      end
      private_class_method :annotate_tool_description

      def deep_dup(obj)
        case obj
        when Hash
          obj.each_with_object({}) { |(k, v), result| result[k] = deep_dup(v) }
        when Array
          obj.map { |v| deep_dup(v) }
        else
          obj
        end
      end
      private_class_method :deep_dup

      # Serialize the per-app unlock state for session export (reproducibility).
      #
      # Only the `unlocked` tool lists are persisted; `triggered_events` and
      # `scanned_count` are transient scanning bookkeeping that is rebuilt on
      # replay. Returns nil when nothing has been unlocked, so callers can omit
      # the key from the export payload entirely.
      def export_unlocked(session)
        pt = session && session[:progressive_tools]
        return nil unless pt.is_a?(Hash) && !pt.empty?

        out = {}
        pt.each do |app_name, state|
          next unless state.is_a?(Hash)
          unlocked = Array(state[:unlocked] || state["unlocked"]).map(&:to_s).reject(&:empty?)
          out[app_name.to_s] = unlocked unless unlocked.empty?
        end
        out.empty? ? nil : out
      end

      # Restore unlock state produced by export_unlocked back into the session.
      # Idempotent and tolerant of missing/blank data (a no-op then). Rebuilds
      # the standard state shape so subsequent visible_tools calls see the
      # unlocked tools immediately.
      def import_unlocked(session, data)
        return unless session.respond_to?(:[]=) && data.is_a?(Hash)

        data.each do |app_name, unlocked|
          names = Array(unlocked).map(&:to_s).reject(&:empty?)
          next if names.empty?
          state = ensure_state(session, AppNames.current(app_name))
          names.each { |n| state[:unlocked] << n unless state[:unlocked].include?(n) }
        end
      end

      def ensure_state(session, app_name)
        session[:progressive_tools] ||= {}
        session[:progressive_tools][app_name.to_s] ||= {
          unlocked: [],
          triggered_events: [],
          scanned_count: 0
        }
        state = session[:progressive_tools][app_name.to_s]
        state[:unlocked] ||= []
        state[:triggered_events] ||= []
        state[:scanned_count] ||= 0
        state
      end

      def scan_for_unlock_requests(session, app_name, metadata, state)
        messages = Array(session[:messages])
        start_index = state[:scanned_count]
        return if start_index >= messages.length

        messages[start_index..-1].each do |msg|
          next unless msg.is_a?(Hash)
          text = msg["text"] || msg[:text]
          next unless text.is_a?(String) && !text.empty?

          text.scan(REQUEST_TOOL_REGEX) do |match|
            unlock!(state, unlock_targets(session, app_name, metadata, Array(match).first))
          end
        end

        state[:scanned_count] = messages.length
      end
      private_class_method :scan_for_unlock_requests

      # Build a mapping from an unlock key (a tool-group name or event) to the
      # list of tool names it unlocks. A single key (e.g. a group like
      # "web_search_tools") can map to MANY tools, so values are arrays: this is
      # what makes request_tool("<group>") unlock the whole bundle rather than a
      # single tool.
      def extract_unlockable(metadata)
        mapping = {}
        Array(metadata[:conditional]).each do |entry|
          next unless entry.is_a?(Hash)
          entry = deep_symbolize(entry)
          tool_name = entry[:name].to_s
          next if tool_name.empty?
          Array(entry[:unlock_conditions]).each do |condition|
            next unless condition.is_a?(Hash)
            condition = deep_symbolize(condition)
            key = condition[:tool_request] || condition[:event]
            next unless key
            key = key.to_s
            mapping[key] ||= []
            mapping[key] << tool_name unless mapping[key].include?(tool_name)
          end
        end
        mapping
      end
      private_class_method :extract_unlockable

      def apply_event_unlocks(metadata, state)
        triggered = state[:triggered_events]
        return if triggered.nil? || triggered.empty?

        Array(metadata[:conditional]).each do |entry|
          next unless entry.is_a?(Hash)
          entry = deep_symbolize(entry)
          tool_name = entry[:name].to_s
          next if tool_name.empty? || state[:unlocked].include?(tool_name)

          Array(entry[:unlock_conditions]).each do |condition|
            next unless condition.is_a?(Hash)
            condition = deep_symbolize(condition)
            if condition[:event] && triggered.include?(condition[:event].to_s)
              state[:unlocked] << tool_name
              break
            end
          end
        end
      end
      private_class_method :apply_event_unlocks

      def extract_tool_name(tool)
        return tool.name if tool.respond_to?(:name)

        if tool.is_a?(Hash)
          function = tool["function"] || tool[:function]
          return function["name"] if function.is_a?(Hash) && function["name"]
          return function[:name] if function.is_a?(Hash) && function[:name]
          return tool["name"] if tool["name"]
          return tool[:name] if tool[:name]
        end

        nil
      end
      private_class_method :extract_tool_name

      def deep_symbolize(obj)
        case obj
        when Hash
          obj.each_with_object({}) do |(k, v), result|
            key = k.is_a?(String) ? k.to_sym : k
            result[key] = deep_symbolize(v)
          end
        when Array
          obj.map { |v| deep_symbolize(v) }
        else
          obj
        end
      end
      private_class_method :deep_symbolize
    end
  end
end
