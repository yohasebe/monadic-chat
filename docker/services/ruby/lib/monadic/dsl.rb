# Add required utilities
require_relative 'utils/fa_icons'
begin
  require_relative 'utils/mdsl_validator'
rescue LoadError
  # mdsl_validator is optional
end
require_relative 'utils/provider_model_cache'
require_relative 'own_instructions'
require_relative 'shared_tools/registry'
require_relative 'shared_tools/file_operations'
require_relative 'shared_tools/workbench_tools'
require_relative 'shared_tools/python_execution'
require_relative 'shared_tools/web_search_tools'
require_relative 'shared_tools/app_creation'
require_relative 'shared_tools/file_reading'
require_relative 'shared_tools/page_opener'
require_relative 'shared_tools/scratch_browser'
require_relative 'shared_tools/browser_tools'
require_relative 'shared_tools/audio_transcription'
require_relative 'shared_tools/image_analysis'
require_relative 'shared_tools/video_analysis'
require_relative 'shared_tools/session_context'
require_relative 'shared_tools/planning'
require_relative 'shared_tools/verification'
require_relative 'shared_tools/parallel_dispatch'
require_relative 'shared_tools/parallel_python_execution'
require_relative 'shared_tools/notebooks'
require_relative 'shared_tools/library_search'
require_relative 'shared_tools/past_chats'
require_relative 'shared_tools/common_ground'
require_relative 'shared_tools/media'
require_relative 'shared_tools/drawio'
require_relative 'shared_tools/mermaid'
require_relative 'shared_tools/syntax_tree'
require_relative 'shared_tools/tikz'
require_relative 'shared_tools/music_features'
require_relative 'shared_tools/music_critique'
require_relative 'shared_tools/image_creation'
require_relative 'shared_tools/speech_file'
require_relative 'shared_tools/media_creation'
require_relative 'utils/system_prompt_injector'
require_relative 'workbench/desk'
require_relative 'dsl/built_in_apps'
require_relative 'dsl/configurations'
require_relative 'dsl/loader'
require_relative 'dsl/provider_config'
require_relative 'dsl/tool_definitions'
require_relative 'dsl/tool_formatters'

# Add the app method to top-level scope to enable the simplified DSL
def app(name, &block)
  MonadicDSL.app(name, &block)
end

module MonadicDSL
  # Base class for application state management

  # The following setting parameters are available for defining applications:
  #
  # - image: Enables image handling and attachments in the UI
  # - pdf: Enables PDF document upload, parsing, and interaction
  # - easy_submit: Enables submitting messages on Enter key (without needing to click Send)
  # - auto_speech: Enables automatic text-to-speech for assistant messages
  # - initiate_from_assistant: Allows assistant to proactively send follow-up messages
  # - mermaid: Enables Mermaid diagram rendering and interaction for flowcharts and diagrams
  # - abc: Enables ABC music notation rendering and playback for music composition
  # - tools: Defines function-calling capabilities available to the model
  # - image_generation: Enables AI image generation within the conversation
  # - websearch: Enables web search functionality for retrieving external information (web_search)
  # - jupyter: Enables access to Jupyter notebooks in the conversation
  # - temperature: Controls randomness in model responses (0.0-2.0)
  # - model: Specifies which AI model to use for this app
  # - group: Groups apps by provider (e.g., "OpenAI", "Anthropic", "Google")
  # - app_name: Defines the display name of the application
  # - description: Provides UI description text for the application
  # - icon: Specifies the FontAwesome icon to use for the app
  # - initial_prompt: Sets the system prompt/instructions for the model
  # - disabled: Indicates if the app should be disabled (e.g., when API key is missing)
  # - reasoning_effort: Controls the depth of reasoning (e.g., "high")
  # - context_size: Controls the context window size for the conversation
  # - max_tokens: Specifies the maximum number of tokens to generate (max_output_tokens)
  #
  # Note: Some parameters support aliases (shown in parentheses) for backward compatibility:
  # - websearch (web_search)
  # - max_tokens (max_output_tokens)

  class AppState
    attr_reader :name
    attr_accessor :settings, :features, :ui, :prompts
    
    def initialize(name)
      @name = name
      @settings = {}
      @features = {}
      @ui = {}
      @prompts = {}
    end
    
    # Bind operation for state transformation

    def bind(&block)
      Result.new(block.call(self))
    rescue StandardError => e
      Result.new(nil, e)
    end
    
    # Map operation for value transformation

    def map(&block)
      bind { |state| self.class.new(block.call(state)) }
    end
    
    # Validate the current state

    def validate!
      raise ValidationError, "Name is required" unless @name
      raise ValidationError, "Settings are required" if @settings.empty?
      raise ValidationError, "Provider is required" unless @settings[:provider]
      true
    end
  end
  
  # Result monad for error handling

  class Result
    attr_reader :value, :error
    
    def initialize(value, error = nil)
      @value = value
      @error = error
    end
    
    def bind(&block)
      return self if @error
      begin
        block.call(@value)
      rescue => e
        Result.new(nil, e)
      end
    end
    
    def map(&block)
      bind { |value| Result.new(block.call(value)) }
    end
    
    def success?
      !@error
    end
  end
  
  
  class ConfigurationError < StandardError; end

  # Raised by `based_on` while the app it names is not defined yet.
  class BaseNotDefined < StandardError
    attr_reader :base

    def initialize(base)
      @base = base
      super("based_on: no app '#{base}' is defined")
    end
  end

  # The definition block of each app, by name: what `based_on` evaluates.
  DEFINITIONS = {}
  # Apps waiting for the app they are based on, by that app's name.
  WAITING = Hash.new { |waiting, base| waiting[base] = [] }

  # The apps whose base was never defined, as [app, base] pairs.
  def self.waiting_apps
    WAITING.flat_map { |base, apps| apps.map { |name, _block| [name, base] } }
  end

  # Per-app capability defaults. Apps that omit a flag inherit these
  # values; MDSL `features do; library_save false; ...; end` overrides
  # explicitly. Defaults bias toward KB-only conversational apps because
  # that is the dominant pattern; PF and artifact-centric apps are the
  # explicit exceptions and must opt out via MDSL.
  CAPABILITY_DEFAULTS = {
    library_save: true,
    library_search: true
  }.freeze

  # Apply MDSL-declared capabilities + defaults + invariant
  # validation. Run AFTER the MDSL block has
  # populated state.features and state.settings, BEFORE library_search
  # auto-injection.
  #
  # Decision order:
  #   1. Read MDSL-declared library_save / library_search
  #      from features, falling back to CAPABILITY_DEFAULTS.
  #   2. Validate the cross-flag invariant: library_search=true
  #      implies library_save=true (search without save is a no-op
  #      since results would have nowhere to come from).
  def self.finalize_capabilities!(state)
    # MDSL may write to either state.features (preferred — `features do`
    # block) or state.settings directly; we read both for backward
    # compat. nil indicates "not declared".
    declared_save   = first_nonnil(state.features[:library_save],   state.settings[:library_save])
    declared_search = first_nonnil(state.features[:library_search], state.settings[:library_search])

    save_value   = declared_save.nil?   ? CAPABILITY_DEFAULTS[:library_save]   : !!declared_save
    search_value = declared_search.nil? ? CAPABILITY_DEFAULTS[:library_search] : !!declared_search

    if search_value && !save_value
      raise ConfigurationError,
            "App '#{state.name}': library_search=true requires library_save=true. " \
            "Searching a Library this app cannot keep its chats in is " \
            "self-contradictory. Either set library_save true or set library_search false."
    end

    state.settings[:library_save] = save_value
    state.settings[:library_search] = search_value

    finalize_anonymize!(state)
    finalize_behaviors!(state)
    inject_common_ground!(state)
    finalize_desk!(state)
  end

  # `behaviors`: the ways of working the user can choose from, message by
  # message, in the app's chats. `behavior`: the one way every chat of the
  # app works. An app declares one of the two, or neither to work by none
  # (Monadic::Behaviors).
  def self.finalize_behaviors!(state)
    offered = Array(state.features[:behaviors]).map(&:to_s).uniq
    fixed = Array(state.features[:behavior]).map(&:to_s)
    unknown = (offered + fixed) - Monadic::Behaviors::KNOWN
    unless unknown.empty?
      raise ConfigurationError,
            "App '#{state.name}': no behavior is named '#{unknown.first}' (behaviors: #{Monadic::Behaviors::KNOWN.join(', ')})."
    end
    if fixed.size > 1 || (fixed.any? && offered.any?)
      raise ConfigurationError,
            "App '#{state.name}': behavior names the one way its chats work; behaviors lists those the user can choose from. Declare one of the two."
    end

    state.features[:behaviors] = offered if state.features.key?(:behaviors)
    state.features[:behavior] = fixed.first if state.features.key?(:behavior)
  end

  # `only_tools` (default: no further limit): the tools the app's chats
  # offer the model, by name (Monadic::OnlyTools), where the other settings
  # offer them too. An app whose user's words are not
  # requests (an interpreter) names the few it calls, and offers none of
  # those of the app it is based on or of those every app is given.
  def self.finalize_only_tools!(state)
    return unless state.features.key?(:only_tools)

    declared = Array(state.features[:only_tools]).map(&:to_s).uniq
    raise ConfigurationError, "App '#{state.name}': only_tools names no tool." if declared.empty?

    require_relative 'utils/tool_dispatch_guard'
    unknown = declared - Monadic::Utils::ToolDispatchGuard.offered_names(state.settings[:tools]).to_a
    unless unknown.empty?
      raise ConfigurationError, "App '#{state.name}': only_tools names '#{unknown.first}', which is not a tool of the app."
    end

    state.features[:only_tools] = declared
  end

  # The app's `desk` block (Monadic::Workbench::Desk): kept only when it
  # differs from the defaults, so an app that writes the defaults is the
  # same app as one that writes nothing.
  def self.finalize_desk!(state)
    declared = state.settings.delete(:desk_declared)
    return unless declared

    resolved = Monadic::Workbench::Desk.resolve(state.name, declared)
    state.settings[:desk] = resolved unless Monadic::Workbench::Desk.default?(resolved)
  end

  # `anonymize` (default false): the app offers hiding words in its chats
  # (the Anonymize button). A chat that hides words has no speech and no
  # work screen (Monadic::Utils::Privacy::Taint), so the app must work with
  # text alone: it reads nothing aloud by itself.
  def self.finalize_anonymize!(state)
    declared = state.features[:anonymize]
    unless [nil, true, false].include?(declared)
      raise ConfigurationError, "App '#{state.name}': anonymize must be true or false."
    end

    if declared == true && [true, "true"].include?(state.features[:auto_speech])
      raise ConfigurationError, "App '#{state.name}': anonymize true cannot be used with auto_speech true."
    end

    state.features[:anonymize] = declared == true
  end

  # Helper: pick the first non-nil value from the args. Used to merge
  # MDSL declarations that may live in either state.features (modern
  # `features do` block) or state.settings (legacy direct write).
  def self.first_nonnil(*values)
    values.find { |v| !v.nil? }
  end

  # True when the app should auto-import library_search. Reads the
  # capability flag set by finalize_capabilities!.
  def self.library_search_eligible?(state)
    state.settings[:library_search] == true
  end

  # True when the app keeps its chats in the Library.
  # Thin wrapper over the capability flag for symmetry.
  def self.library_save_eligible?(state)
    state.settings[:library_save] == true
  end

  def self.library_search_already_imported?(state)
    (state.settings[:imported_tool_groups] || []).any? { |g| g[:name] == :library_search }
  end

  # After the user's MDSL block runs, ensure library_search is wired into
  # eligible apps even when they did not declare a `tools do` block at
  # all. The tools follow the setting (Library::InChats; Settings, Sources
  # the AI can use), so this injection makes them available to the app.
  def self.inject_library_search!(state)
    provider = state.settings[:provider].to_s.downcase.to_sym
    tool_config = ToolConfiguration.new(state, provider)
    # Imported as `conditional`; ProgressiveToolManager then shows it exactly
    # while the setting allows it (it is never unlocked through request_tool).
    # The tools also return a disabled message while the setting is off.
    tool_config.import_shared_tools(:library_search, visibility: "conditional")
    import_past_chats(tool_config, state)
    new_tools = tool_config.to_h

    # Merge with any existing tools the user already configured. The
    # provider-specific wrapper differs (Gemini uses a function_declarations
    # hash, others use plain arrays), so we handle both shapes.
    existing = state.settings[:tools]
    state.settings[:tools] = merge_tools_for_provider(provider, existing, new_tools)
  end

  # An app that searches the Library has the tools of the past chats too
  # (MonadicSharedTools::PastChats; whether they are open is asked in each
  # chat).
  def self.import_past_chats(tool_config, state)
    return if (state.settings[:imported_tool_groups] || []).any? { |g| g[:name] == :past_chats }

    tool_config.import_shared_tools(:past_chats, visibility: "always")
  end

  # An app whose definition says `common_ground true` has the tool that
  # changes what its chats agreed on (Monadic::CommonGround).
  def self.inject_common_ground!(state)
    return unless state.features[Monadic::CommonGround::SETTING.to_sym] == true

    provider = state.settings[:provider].to_s.downcase.to_sym
    tool_config = ToolConfiguration.new(state, provider)
    tool_config.import_shared_tools(:common_ground, visibility: "always")
    state.settings[:tools] = merge_tools_for_provider(provider, state.settings[:tools], tool_config.to_h)
  end

  def self.file_operations_already_imported?(state)
    (state.settings[:imported_tool_groups] || []).any? { |g| g[:name] == :file_operations }
  end

  def self.workbench_already_imported?(state)
    (state.settings[:imported_tool_groups] || []).any? { |g| g[:name] == :workbench }
  end

  def self.documents_already_imported?(state)
    (state.settings[:imported_tool_groups] || []).any? { |g| g[:name] == :documents }
  end

  # An app with a behavior that writes a document on the work screen gets
  # the tool for it (write_section), closed for a message answered without
  # one (Monadic::Behaviors.closed_tool_names).
  def self.inject_documents!(state)
    names = [*state.features[:behaviors], *state.features[:behavior]]
    return unless names.any? { |name| Monadic::Behaviors::TOOL_GROUPS[name] == :documents }

    provider = state.settings[:provider].to_s.downcase.to_sym
    tool_config = ToolConfiguration.new(state, provider)
    tool_config.import_shared_tools(:documents, visibility: "always")
    state.settings[:tools] = merge_tools_for_provider(provider, state.settings[:tools], tool_config.to_h)
  end

  # Every app can show a file of the shared folder in the work screen
  # (show_on_workbench): it calls no provider's API, so it is offered
  # whatever the provider. Non-tool-capable models never receive it.
  def self.inject_workbench!(state)
    provider = state.settings[:provider].to_s.downcase.to_sym
    tool_config = ToolConfiguration.new(state, provider)
    tool_config.import_shared_tools(:workbench, visibility: "always")
    state.settings[:tools] = merge_tools_for_provider(provider, state.settings[:tools], tool_config.to_h)
  end

  # The groups every app has: the sources it can read (Monadic Chat's
  # manual and Wikipedia), which call no provider's API, and the second
  # opinion, which asks another provider only once the user agreed
  # (Monadic::SecondOpinion), and the work screen's browser
  # (MonadicSharedTools::BrowserTools). They are offered whatever the
  # provider, as far as the app's desk (`help`, `wikipedia`,
  # `second_opinion`, `browser`) and the settings allow (Workbench::Desk,
  # ProgressiveToolManager.closed_tool_names). The analysis of a video or
  # audio file of the work screen (`media`) runs on the app's own provider,
  # so it is added only for a provider that can run it
  # (ANALYSIS_GROUP_CAPABILITIES). Non-tool-capable models never receive
  # them.
  SOURCE_GROUPS = %i[manual wikipedia second_opinion browser media].freeze

  # Adds group unless the app already has it or a tool of the same name
  # (its own tool is kept, and the group's methods are not mixed in over it).
  def self.inject_source!(state, group)
    return if (state.settings[:imported_tool_groups] || []).any? { |g| g[:name] == group }

    own = tool_entries(state.settings[:tools]).filter_map { |tool| tool_name_of(tool) }
    return if MonadicSharedTools::Registry.tools_for(group).any? { |spec| own.include?(spec.name) }

    provider = state.settings[:provider].to_s.downcase.to_sym
    tool_config = ToolConfiguration.new(state, provider)
    tool_config.import_shared_tools(group, visibility: "always")
    state.settings[:tools] = merge_tools_for_provider(provider, state.settings[:tools], tool_config.to_h)
  end

  # The tool entries of an app's tools, in either shape (Gemini's
  # function_declarations hash or an Array).
  def self.tool_entries(tools)
    return Array(tools['function_declarations'] || tools[:function_declarations]) if tools.is_a?(Hash)

    Array(tools)
  end

  def self.tool_name_of(tool)
    return nil unless tool.is_a?(Hash)

    fn = tool[:function] || tool['function']
    (fn && (fn[:name] || fn['name'])) || tool[:name] || tool['name']
  end

  # After the user's MDSL block runs, ensure shared-folder read/write is wired
  # into EVERY app so `${SHARED}` is actionable everywhere — file
  # interaction (editing local images, supplying source text, saving
  # transcripts) is broadly useful and reflects Monadic Chat's Docker shared-
  # folder integration. Unlike library_search this is unconditional: no
  # per-app eligibility and no opt-out. Non-tool-capable models simply never
  # receive the tools (the vendor helpers gate on `tool_capability`), so this
  # is a no-op for them rather than an error. Visibility "always" matches the
  # apps that already import :file_operations.
  def self.inject_file_operations!(state)
    provider = state.settings[:provider].to_s.downcase.to_sym
    tool_config = ToolConfiguration.new(state, provider)
    tool_config.import_shared_tools(:file_operations, visibility: "always")
    new_tools = tool_config.to_h

    existing = state.settings[:tools]
    state.settings[:tools] = merge_tools_for_provider(provider, existing, new_tools)
  end

  def self.merge_tools_for_provider(provider, existing, additions)
    return dedup_tools_by_name(additions) if existing.nil? || (existing.respond_to?(:empty?) && existing.empty?)
    if provider == :gemini
      existing_arr = (existing.is_a?(Hash) ? (existing['function_declarations'] || []) : []).dup
      additions_arr = (additions.is_a?(Hash) ? (additions['function_declarations'] || []) : []).dup
      { 'function_declarations' => dedup_tools_by_name(existing_arr + additions_arr) }
    elsif existing.is_a?(Array) && additions.is_a?(Array)
      dedup_tools_by_name(existing + additions)
    else
      existing
    end
  end

  # Drop duplicate tools by function name. Each auto-injection ToolConfiguration
  # re-adds request_tool (via ensure_request_tool_defined), so concatenating tool
  # arrays across passes yields duplicate request_tool entries; some providers
  # reject duplicate function names. Keeps the first occurrence.
  def self.dedup_tools_by_name(tools)
    return tools unless tools.is_a?(Array)
    seen = {}
    tools.each_with_object([]) do |tool, result|
      name = tool_name_of(tool)
      if name.nil?
        result << tool
      elsif !seen[name]
        seen[name] = true
        result << tool
      end
    end
  end

  # Module methods

  # App definition method
  def self.app(name, &block)
    state = AppState.new(name.gsub(/\s+/, ''))
    BuiltInApps.begun!(state.name)
    # Always store original name as display_name to ensure consistency
    state.settings[:display_name] = name

    # Initialize default values
    state.features = {}
    state.settings[:provider] = "OpenAI"
    # model is NOT pre-set here; convert_to_class resolves it per-provider
    # via providerDefaults (SSOT) or ENV variable
    state.settings[:temperature] = 0.7

    # Process the DSL block. An app based on one that is not defined yet
    # waits for it.
    app_def = SimplifiedAppDefinition.new(state)
    begin
      app_def.instance_eval(&block)
    rescue BaseNotDefined => e
      WAITING[e.base] << [name, block]
      return nil
    end
    DEFINITIONS[state.name] = block

    # Resolve per-app capability flags from MDSL declarations + defaults
    # overrides. This must run BEFORE library_search
    # auto-injection because the injection eligibility now reads the
    # resolved state.settings[:library_search] flag.
    finalize_capabilities!(state)

    # Auto-inject library_search for eligible conversational apps that
    # did not opt in themselves. Eligibility is the AND of (per-app
    # capability flag from MDSL) and (provider supports tool calling).
    if library_search_eligible?(state) && !library_search_already_imported?(state)
      begin
        inject_library_search!(state)
      rescue StandardError => e
        puts "[DSL] library_search auto-inject skipped for #{state.name}: #{e.class}: #{e.message}" if defined?(CONFIG) && CONFIG["EXTRA_LOGGING"]
      end
    end

    # Universal: every app gets shared-folder read/write so ${SHARED} works
    # everywhere. Dedupe against the apps that already import :file_operations.
    unless file_operations_already_imported?(state)
      begin
        inject_file_operations!(state)
      rescue StandardError => e
        puts "[DSL] file_operations auto-inject skipped for #{state.name}: #{e.class}: #{e.message}" if defined?(CONFIG) && CONFIG["EXTRA_LOGGING"]
      end
    end

    unless workbench_already_imported?(state)
      begin
        inject_workbench!(state)
      rescue StandardError => e
        puts "[DSL] workbench auto-inject skipped for #{state.name}: #{e.class}: #{e.message}" if defined?(CONFIG) && CONFIG["EXTRA_LOGGING"]
      end
    end

    unless documents_already_imported?(state)
      begin
        inject_documents!(state)
      rescue StandardError => e
        puts "[DSL] documents auto-inject skipped for #{state.name}: #{e.class}: #{e.message}" if defined?(CONFIG) && CONFIG["EXTRA_LOGGING"]
      end
    end

    SOURCE_GROUPS.each do |group|
      inject_source!(state, group)
    rescue StandardError => e
      puts "[DSL] #{group} auto-inject skipped for #{state.name}: #{e.class}: #{e.message}" if defined?(CONFIG) && CONFIG["EXTRA_LOGGING"]
    end

    # After the tools every app is given: one of them can be named too.
    finalize_only_tools!(state)

    # Debug the state
    puts "After DSL eval: #{state.name}, display_name: #{state.settings[:display_name]}" if defined?(CONFIG) && CONFIG["EXTRA_LOGGING"]

    convert_to_class(state)
    BuiltInApps.defined!(state.name)
    # One that fails is left out alone: this app and the others are whole.
    WAITING.delete(state.name)&.each do |waiting_name, waiting_block|
      app(waiting_name, &waiting_block)
    rescue StandardError, ScriptError => e
      warn "Warning: Failed to load app '#{waiting_name}' (based on #{state.name}): #{e.message}"
      ($MONADIC_LOADING_ERRORS ||= []) << { app: waiting_name, file: "#{waiting_name}.mdsl", error: e.message }
    end
    state
  end
  
  # The settings of a `desk do ... end` block. A setting it does not have,
  # or one written twice with different values, fails the app's load.
  class DeskConfiguration
    def initialize(state)
      @state = state
      @declared = (@state.settings[:desk_declared] ||= {})
    end

    Monadic::Workbench::Desk::VALUES.each_key do |key|
      define_method(key) { |value| declare(key, value) }
    end

    def method_missing(name, *_args)
      raise ConfigurationError,
            "App '#{@state.name}': desk has no setting '#{name}' " \
            "(settings: #{Monadic::Workbench::Desk::VALUES.keys.join(', ')})."
    end

    def respond_to_missing?(_name, _include_private = false)
      false
    end

    private

    def declare(key, value)
      if @declared.key?(key) && @declared[key] != value
        raise ConfigurationError,
              "App '#{@state.name}': desk #{key} is written twice (#{@declared[key].inspect} and #{value.inspect})."
      end

      @declared[key] = value
    end
  end

  # Simplified app definition class
  class SimplifiedAppDefinition
    def initialize(state)
      @state = state
    end
    
    def description(text = nil, &block)
      if block_given?
        # Multi-language description using block syntax
        desc_builder = DescriptionBuilder.new
        desc_builder.instance_eval(&block)
        @state.ui[:description] = desc_builder.descriptions
      else
        # Single string description (backward compatibility)
        @state.ui[:description] = text
      end
    end
    
    def icon(name)
      @state.ui[:icon] = IconHelper.to_html(name)
    end
    
    def app_name(name)
      @state.settings[:app_name] = name
    end
    
    def display_name(name)
      @state.settings[:display_name] = name
    end
    
    def system_prompt(text)
      @state.prompts[:initial] = text
    end

    # The app is the app named (of the same provider) with what follows
    # changed: its definition is evaluated here first, so it is written
    # before anything else. The app keeps its own name.
    def based_on(name)
      base = name.to_s.gsub(/\s+/, '')
      block = MonadicDSL::DEFINITIONS[base]
      raise MonadicDSL::BaseNotDefined, base unless block
      unless @state.prompts.empty? && @state.ui.empty? && @state.features.empty?
        raise ConfigurationError, "App '#{@state.name}': based_on comes first in the definition."
      end

      own_name = @state.settings[:display_name]
      instance_eval(&block)
      @state.settings[:display_name] = own_name
      # Whether its chats take the user's own instructions and keep what was
      # agreed on, and the ways of working they have, are each app's to say, not the base's.
      [@state.features, @state.settings].each do |declared|
        [Monadic::OwnInstructions::SETTING, Monadic::CommonGround::SETTING, "behaviors", "behavior"].each do |key|
          declared.delete(key)
          declared.delete(key.to_sym)
        end
      end
    end

    # Text added after the system prompt the app has so far (the one of
    # the app it is based on).
    def prompt_addition(text)
      unless @state.prompts[:initial]
        raise ConfigurationError, "App '#{@state.name}': prompt_addition needs a system prompt to add to."
      end

      @state.prompts[:initial] = "#{@state.prompts[:initial].rstrip}\n\n#{text.strip}\n"
    end
    
    # Module include support
    def include_modules(*modules)
      @state.settings[:include_modules] = Array(@state.settings[:include_modules]) | modules.map(&:to_s)
    end
    
    # Settings of earlier versions: read and not used.
    def monadic(_value = nil); end

    def context_schema; end
    
    # Assistant initiation flag
    def initiate_from_assistant(value)
      @state.features[:initiate_from_assistant] = value
    end
    
    def llm(&block)
      LLMConfiguration.new(@state).instance_eval(&block)
    end
    
    def features(&block)
      SimplifiedFeatureConfiguration.new(@state).instance_eval(&block)
    end

    # What the AI may do with the work screen (Monadic::Workbench::Desk).
    def desk(&block)
      raise ConfigurationError, "App '#{@state.name}': desk takes a block (desk do ... end)." unless block

      DeskConfiguration.new(@state).instance_eval(&block)
    end
    
    # Anthropic Context Management (beta, default-on for models that support it).
    # Usage:
    #   context_management do              # custom edits (overrides default clear_thinking/clear_tool_uses)
    #     edits [...]
    #   end
    #   context_management false           # explicit opt-out → fall back to context_size sliding window only
    def context_management(enable = nil, &block)
      if block_given?
        config = ContextManagementConfiguration.new
        config.instance_eval(&block)
        @state.settings[:context_management] = config.to_hash
      elsif enable == false
        # Explicit opt-out sentinel: claude_helper checks `== false`
        # and skips attaching context_management, leaving context_size
        # (client-side sliding window) as the only trimming mechanism.
        @state.settings[:context_management] = false
      end
    end

    # OpenAI Compaction (Responses API server-side compaction, GA).
    # Default-on: apps inherit the default threshold unless they opt out.
    # Usage:
    #   compaction                         # explicit default (same as not specifying)
    #   compaction do
    #     compact_threshold 180_000        # custom threshold
    #   end
    #   compaction false                   # explicit opt-out → fall back to context_size sliding window only
    def compaction(enable = nil, &block)
      if block_given?
        config = CompactionConfiguration.new
        config.instance_eval(&block)
        @state.settings[:compaction] = config.to_hash
      elsif enable == false
        # Explicit opt-out sentinel: openai_helper checks `== false`
        # and skips attaching context_management, leaving context_size
        # (client-side sliding window) as the only trimming mechanism.
        @state.settings[:compaction] = false
      elsif enable.is_a?(Hash)
        @state.settings[:compaction] = enable
      else
        @state.settings[:compaction] = { compact_threshold: CompactionConfiguration::DEFAULT_COMPACT_THRESHOLD }
      end
    end

    # A `privacy do` block has no effect: words are hidden per chat with the
    # Anonymize button. It is accepted so an app that has one still loads.
    def privacy(*)
      warn "[DSL] App '#{@state.name}': `privacy do` has no effect and can be removed. " \
           "The Library stays available in this app unless it declares " \
           "`library_save false` and `library_search false` in its features."
    end

    # Vocabulary: shared ${TOKEN} variables between the user and the assistant.
    # `${SHARED}` is ON by default for every app (Monadic Chat's shared-folder
    # integration is universal) — no declaration is needed to get it. An app
    # only declares this block to:
    #   * opt out entirely:        vocabulary false
    #   * (future) add other tokens: vocabulary do; use :other; end
    def vocabulary(arg = nil, &block)
      config = VocabularyConfiguration.new
      config.disable! if arg == false
      config.instance_eval(&block) if block_given?
      @state.settings[:vocabulary] = config.to_hash
    end

    # Advisor Tool opt-in (Anthropic Advisor Tool beta).
    # Usage:
    #   advisor_tool  # enable with defaults (claude-opus-5-6)
    #   advisor_tool do
    #     model    "claude-opus-5-6"
    #     max_uses 3
    #     caching  true
    #   end
    def advisor_tool(enable = nil, &block)
      if block_given?
        config = AdvisorToolConfiguration.new
        config.instance_eval(&block)
        @state.settings[:advisor_tool] = config.to_hash
      elsif enable == false
        @state.settings[:advisor_tool] = nil
      elsif enable.is_a?(Hash)
        @state.settings[:advisor_tool] = enable
      else
        @state.settings[:advisor_tool] = { model: AdvisorToolConfiguration::DEFAULT_MODEL }
      end
    end

    def tools(tools_array = nil, &block)
      if tools_array
        # Direct array of tools provided (e.g., for Gemini/OpenAI style)
        @state.settings[:tools] = tools_array
      elsif block_given?
        # Convert provider to symbol
        provider = @state.settings[:provider].to_s.downcase.to_sym

        # One configuration for the whole definition: a second `tools`
        # block (an app based on another adding its own) adds to the first.
        tool_config = (@tool_config ||= ToolConfiguration.new(@state, provider))
        tool_config.instance_eval(&block)

        # Auto-inject library_search into the SAME ToolConfiguration so
        # progressive_tools metadata, formatter wrapping, and tool count
        # stay coherent with whatever the user declared. The tools follow
        # the setting (Library::InChats).
        if MonadicDSL.library_search_eligible?(@state) &&
           !MonadicDSL.library_search_already_imported?(@state)
          begin
            # Same visibility as `inject_library_search!`.
            tool_config.import_shared_tools(:library_search, visibility: "conditional")
            MonadicDSL.import_past_chats(tool_config, @state)
          rescue StandardError => e
            puts "[DSL] library_search inline-inject skipped for #{@state.name}: #{e.class}: #{e.message}" if defined?(CONFIG) && CONFIG["EXTRA_LOGGING"]
          end
        end

        @state.settings[:tools] = tool_config.to_h
      end
    end

    def agents(&block)
      if block_given?
        config = AppAgentsConfiguration.new
        config.instance_eval(&block)
        @state.settings[:agents] = config.to_hash
      end
    end

    # Import shared tools at app level (delegates to ToolConfiguration)
    # This allows import_shared_tools to be called outside of tools {} block
    # Uses a persistent ToolConfiguration to accumulate tools across multiple calls
    def import_shared_tools(*groups, **options)
      provider = @state.settings[:provider].to_s.downcase.to_sym
      @tool_config ||= ToolConfiguration.new(@state, provider)

      @tool_config.import_shared_tools(*groups, **options)

      @state.settings[:tools] = @tool_config.to_h
    end

    # App-level sugar for declaring reachable (conditional) skill groups outside a
    # tools {} block. Delegates to ToolConfiguration#reachable_skills; `:safe`
    # expands to the read-only Registry.safe_groups pool.
    def reachable_skills(*groups, **options)
      provider = @state.settings[:provider].to_s.downcase.to_sym
      @tool_config ||= ToolConfiguration.new(@state, provider)

      @tool_config.reachable_skills(*groups, **options)

      @state.settings[:tools] = @tool_config.to_h
    end
  end

  # Helper method to convert simplified state to class
  def self.convert_to_class(state)
    # Get standardized provider configuration
    provider_config = ProviderConfig.new(state.settings[:provider])
    helper_module = provider_config.helper_module
    
    # Build fallback model list using configured models, providerDefaults, and defaults
    fallback_models = []
    fallback_models.concat(Array(state.settings[:models])) if state.settings[:models]
    fallback_models << state.settings[:model] if state.settings[:model]
    # Add providerDefaults chat list as additional fallback
    pd_models = Monadic::Utils::ModelSpec.get_provider_models(provider_config.standard_key, "chat")
    fallback_models.concat(pd_models) if pd_models
    fallback_models = fallback_models.flatten.compact.map(&:to_s).map(&:strip).reject(&:empty?).uniq
    fallback_literal = if fallback_models.empty?
      "[]"
    else
      "[#{fallback_models.map { |m| m.inspect }.join(', ')}]"
    end

    # Get model list via helper module with centralized fallback handling
    model_list_code = "Monadic::Utils::ProviderModelCache.fetch('#{provider_config.standard_key}', fallback: #{fallback_literal}) do\n        defined?(#{helper_module}) ? Array(#{helper_module}.list_models) : []\n      end"

    # Debug the state
    puts "Converting class: #{state.name}, app_name: #{state.settings[:app_name]}" if defined?(CONFIG) && CONFIG["EXTRA_LOGGING"]

    # Make sure app_name is set from either settings or features
    app_name = state.settings[:app_name] || state.name
    
    # Use display_name if provided, otherwise use app_name
    display_name = state.settings[:display_name] || app_name

    # Get appropriate environment variable name based on provider
    provider_name = state.settings[:provider].to_s.downcase
    provider_env_var = provider_config.default_model_env

    # Determine model value for class definition
    # Priority: MDSL explicit model > ENV > providerDefaults (SSOT) > hardcoded
    model_value = if state.settings[:model]
                    # Use model from MDSL file if specified
                    state.settings[:model].inspect
                  elsif provider_env_var
                    # Resolve default: providerDefaults (SSOT) > ENV variable
                    default_model = Monadic::Utils::ModelSpec.get_provider_default(provider_config.standard_key, "chat")
                    if default_model.nil?
                      warn "[DSL] No providerDefault for #{provider_config.standard_key}/chat; relying on ENV['#{provider_env_var}']"
                    end
                    "ENV['#{provider_env_var}'] || #{default_model.inspect}"
                  else
                    # Fallback to providerDefaults (providers without ENV variable, e.g. Ollama)
                    pd_default = Monadic::Utils::ModelSpec.get_provider_default(provider_config.standard_key, "chat")
                    if pd_default.nil?
                      warn "[DSL] No providerDefault for #{provider_config.standard_key}/chat and no ENV variable configured"
                    end
                    pd_default.inspect
                  end

    # Construct disabled logic based on API key availability
    if provider_config.api_key_name.nil?
      # A provider without a key (Ollama): whether it runs is asked each time
      # the apps are sent to a page (prepare_apps_data), not here.
      disabled_condition = "false"
    else
      disabled_condition = "!defined?(CONFIG) || !CONFIG[\"#{provider_config.api_key_name}\"]"
    end

    # Add extra modules if specified
    include_modules = state.settings[:include_modules] || []
    include_statements = [helper_module]

    # Automatically include tool module if it exists
    # Remove provider suffix to get base app name
    app_base_name = state.name.sub(/OpenAI|Claude|Gemini|Mistral|Cohere|Grok|DeepSeek|Meta|Ollama$/, '')
    tool_module_name = "#{app_base_name}Tools"
    include_statements << tool_module_name

    include_statements += include_modules

    # Include shared tool modules for imported tool groups, offered to the
    # model or kept for the app's own use (internal)
    group_names = Array(state.settings[:imported_tool_groups]).map { |group_info| group_info[:name] } +
                  Array(state.settings[:internal_tool_groups])
    group_names.uniq.each do |group_name|
      module_name = MonadicSharedTools::Registry.module_name_for(group_name)
      include_statements << module_name if module_name
    end

    include_lines = include_statements.map { |m| "        include #{m} if defined?(#{m})" }.join("\n")
    
    # Use group from features if defined, otherwise use provider's display_group
    group_value = state.features[:group] || provider_config.display_group
    
    # Use models from state if specified, otherwise use provider's model list
    # When neither MDSL model nor models is set, inject providerDefaults into settings
    # so the fallback list is richer for the ProviderModelCache
    if !state.settings[:models]
      pd_chat = Monadic::Utils::ModelSpec.get_provider_models(provider_config.standard_key, "chat")
      if pd_chat && !pd_chat.empty?
        state.settings[:models] = pd_chat
      end
    end

    models_value = if state.settings[:models]
                     state.settings[:models].inspect
                   else
                     model_list_code
                   end
    
    class_def = <<~RUBY
      class #{state.name} < MonadicApp
#{include_lines}

        icon = #{state.ui[:icon].inspect}
        description = #{state.ui[:description].inspect}
        initial_prompt = #{state.prompts[:initial].inspect}

        @settings = {
          provider: #{state.settings[:provider].inspect},
          group: #{group_value.inspect},
          disabled: #{disabled_condition},
          models: #{models_value},
          model: #{model_value},
          temperature: #{state.settings[:temperature]},
          initial_prompt: initial_prompt,
          app_name: #{app_name.inspect},
          display_name: #{display_name.inspect},
          description: description,
          icon: icon,
        }
    RUBY

    # Add feature settings (excluding group which was already set)
    state.features.each do |feature, value|
      next if feature == :group  # Skip group as it's already set above
      class_def << "        @settings[:#{feature}] = #{value.inspect}\n"
    end
    
    # context_size may be written in the llm block or in features; features wins
    if state.settings[:context_size] && !state.features.key?(:context_size)
      class_def << "        @settings[:context_size] = #{state.settings[:context_size].inspect}\n"
    end

    # Add max_tokens if specified
    if state.settings[:max_tokens]
      class_def << "        @settings[:max_tokens] = #{state.settings[:max_tokens].inspect}\n"
    end
    
    # Default reasoning_effort to "none" (thinking disabled) unless the app
    # explicitly opts in. This prevents unexpected thinking token generation
    # and tool call loops. Apps that benefit from reasoning should declare
    # reasoning_effort "low"/"medium"/"high" in their MDSL llm block.
    # It may be written in the llm block or in features; features wins.
    effort = state.features[:reasoning_effort] || state.settings[:reasoning_effort] || "none"
    class_def << "        @settings[:reasoning_effort] = #{effort.inspect}\n"

    # reasoning_content ("disabled"/"enabled") is independent of
    # reasoning_effort: it sets the per-app default for the On/Off reasoning
    # toggle (currently DeepSeek V4). Only emit it when an app opts in so the
    # Web UI can seed the toggle without affecting apps that don't declare it.
    if state.settings[:reasoning_content]
      class_def << "        @settings[:reasoning_content] = #{state.settings[:reasoning_content].inspect}\n"
    end


    # Add tools if specified
    if state.settings[:tools]
      class_def << "        @settings[:tools] = #{state.settings[:tools].inspect}\n"
    end

    if state.settings[:progressive_tools]
      class_def << "        @settings[:progressive_tools] = #{state.settings[:progressive_tools].inspect}\n"
    end

    # Add imported_tool_groups if specified
    if state.settings[:imported_tool_groups]
      class_def << "        @settings[:imported_tool_groups] = #{state.settings[:imported_tool_groups].inspect}\n"
    end

    # What the AI may do with the work screen, when not the defaults
    if state.settings[:desk]
      class_def << "        @settings[:desk] = #{state.settings[:desk].inspect}\n"
    end

    # Tools of groups kept for the app's own use: never offered to the model
    if state.settings[:internal_tool_names]
      class_def << "        @settings[:internal_tool_groups] = #{state.settings[:internal_tool_groups].inspect}\n"
      class_def << "        @settings[:internal_tool_names] = #{state.settings[:internal_tool_names].inspect}\n"
    end

    # Build and add badges
    begin
      require_relative "utils/badge_builder"

      # IMPORTANT: BadgeBuilder expects features as a nested hash
      # but DSL stores them flat in settings. Create a temporary hash with features nested.
      badge_settings = state.settings.dup
      badge_settings[:features] = state.features

      all_badges = Monadic::Utils::BadgeBuilder.build_all_badges(badge_settings)

      # Validate structure before serializing
      unless all_badges.is_a?(Hash) && all_badges[:tools].is_a?(Array) && all_badges[:capabilities].is_a?(Array)
        STDERR.puts "[BadgeBuilder] Invalid badge structure for #{state.name}, using empty badges"
        all_badges = { tools: [], capabilities: [] }
      end

      badges_json = all_badges.to_json
      class_def << "        @settings[:all_badges] = #{badges_json.inspect}\n"
    rescue StandardError => e
      STDERR.puts "[BadgeBuilder] Failed to build badges for #{state.name}: #{e.message}"
      STDERR.puts e.backtrace.first(5).join("\n") if defined?(CONFIG) && CONFIG["EXTRA_LOGGING"]
      # Fail gracefully - empty badges instead of crashing app load
      class_def << "        @settings[:all_badges] = #{({ tools: [], capabilities: [] }.to_json).inspect}\n"
    end

    # Add tool_choice if specified
    if state.settings[:tool_choice]
      class_def << "        @settings[:tool_choice] = #{state.settings[:tool_choice].inspect}\n"
    end
    
    # Add parallel_function_calling if specified
    if state.settings[:parallel_function_calling]
      class_def << "        @settings[:parallel_function_calling] = #{state.settings[:parallel_function_calling].inspect}\n"
    end

    # Add betas if specified
    if state.settings[:betas]
      class_def << "        @settings[:betas] = #{state.settings[:betas].inspect}\n"
    end

    # Add advisor_tool if specified (Anthropic Advisor Tool beta)
    if state.settings[:advisor_tool]
      class_def << "        @settings[:advisor_tool] = #{state.settings[:advisor_tool].inspect}\n"
    end

    # Add context_management if specified (Anthropic Context Management beta).
    # Emit `false` as-is so claude_helper can distinguish explicit opt-out from
    # the unset default (which falls through to the hardcoded default edits).
    unless state.settings[:context_management].nil?
      class_def << "        @settings[:context_management] = #{state.settings[:context_management].inspect}\n"
    end

    # Add compaction if specified (OpenAI Responses API server-side compaction).
    # Emit `false` as-is so openai_helper can distinguish explicit opt-out from
    # the unset default (which defaults to enabled at the default threshold).
    unless state.settings[:compaction].nil?
      class_def << "        @settings[:compaction] = #{state.settings[:compaction].inspect}\n"
    end

    # Vocabulary opt-in tokens (plain symbol data; resolution is runtime).
    unless state.settings[:vocabulary].nil?
      class_def << "        @settings[:vocabulary] = #{state.settings[:vocabulary].inspect}\n"
    end

    # Capability flags resolved by finalize_capabilities!. These are written
    # to state.settings (not state.features) so the generic features-loop
    # above does not pick them up; we have to inject them explicitly so the
    # runtime app instance carries the same boolean the WS layer ships to
    # the frontend's body-class gate.
    unless state.settings[:library_save].nil?
      class_def << "        @settings[:library_save] = #{state.settings[:library_save].inspect}\n"
    end
    unless state.settings[:library_search].nil?
      class_def << "        @settings[:library_search] = #{state.settings[:library_search].inspect}\n"
    end

    # Add agents if specified (internal sub-agents like code_generator, speech_to_text)
    if state.settings[:agents] && !state.settings[:agents].empty?
      class_def << "        @settings[:agents] = #{state.settings[:agents].inspect}\n"
    end

    class_def << "      end\n"

    eval(class_def, TOPLEVEL_BINDING, state.name)
  end

  # Utility method for state conversion to YAML
  def self.to_yaml(app_state)
    {
      name: app_state.name,
      settings: app_state.settings,
      features: app_state.features,
      ui: app_state.ui,
      prompts: app_state.prompts
    }.to_yaml
  end
end
