# frozen_string_literal: true

require_relative 'tool_formatters'
require_relative '../utils/provider_capabilities'

module MonadicDSL
  # Custom error classes
  class ValidationError < StandardError; end

  # Base class for tool definitions with provider-specific validation

  class ToolDefinition
    attr_reader :name,
                :description,
                :parameters,
                :required,
                :enum_values,
                :unlock_conditions

    def initialize(name, description)
      @name = name
      @description = description
      @parameters = {}
      @required = []
      @enum_values = {}
      @visibility = :always
      @unlock_conditions = []
      @unlock_hint = nil
    end

    # Define a parameter with optional enum values and array items

    def parameter(name, type, description, required: false, enum: nil, items: nil)
      @parameters[name] = {
        type: type,
        description: description
      }
      @parameters[name][:items] = items if items
      @enum_values[name] = enum if enum
      @required << name if required
      self
    end

    # Configure tool visibility (e.g., :always, :conditional)

    def visibility(value = nil)
      return @visibility if value.nil?

      normalized = value.to_sym
      unless [:always, :conditional, :hidden].include?(normalized)
        raise ArgumentError, "Unsupported visibility: #{value.inspect}"
      end
      @visibility = normalized
      self
    end

    # Add unlock conditions used for progressive disclosure

    def unlock_when(condition = nil, **kwargs)
      condition_hash =
        if condition.is_a?(Hash) && !condition.empty?
          condition
        elsif kwargs.any?
          kwargs
        else
          raise ArgumentError, "unlock_when requires at least one condition"
        end

      @unlock_conditions << condition_hash.transform_keys(&:to_sym)
      self
    end

    # Offered from the start, no longer waiting to be unlocked: an app that
    # imports always a tool the app it is based on offers conditionally.
    def offer_always!
      @visibility = :always
      @unlock_conditions = []
      @unlock_hint = nil
      self
    end

    # Optional hint shown when suggesting a tool unlock

    def unlock_hint(text = nil)
      return @unlock_hint if text.nil?

      @unlock_hint = text
      self
    end

    alias unlock_recommendation unlock_hint

    # Provider-specific validation

    def validate_for_provider(provider)
      case provider
      when :gemini
        validate_gemini_requirements
      when :openai
        validate_openai_requirements
      when :anthropic
        validate_anthropic_requirements
      when :cohere
        validate_cohere_requirements
      when :mistral
        validate_mistral_requirements
      when :deepseek
        validate_deepseek_requirements
      when :xai
        validate_grok_requirements
      end
    end

    private

    def validate_gemini_requirements
      raise ValidationError, "Invalid tool format for Gemini" unless valid_for_gemini?
    end

    def validate_openai_requirements
      raise ValidationError, "Invalid tool format for OpenAI" unless valid_for_openai?
    end

    def validate_anthropic_requirements
      raise ValidationError, "Invalid tool format for Anthropic" unless valid_for_anthropic?
    end

    def validate_cohere_requirements
      raise ValidationError, "Invalid tool format for Cohere" unless valid_for_cohere?
    end

    def validate_mistral_requirements
      raise ValidationError, "Invalid tool format for Mistral" unless valid_for_mistral?
    end

    def validate_deepseek_requirements
      raise ValidationError, "Invalid tool format for DeepSeek" unless valid_for_deepseek?
    end

    def validate_grok_requirements
      raise ValidationError, "Invalid tool format for Grok" unless valid_for_grok?
    end

    def valid_for_openai? = true
    def valid_for_grok? = true
    def valid_for_gemini? = true
    def valid_for_anthropic? = true
    def valid_for_cohere? = true
    def valid_for_mistral? = true
    def valid_for_deepseek? = true
  end

  # Tool configuration DSL with provider-specific handling

  class ToolConfiguration
    FORMATTERS = {
      openai: ToolFormatters::OpenAIFormatter,
      anthropic: ToolFormatters::ClaudeFormatter,
      claude: ToolFormatters::ClaudeFormatter,
      cohere: ToolFormatters::CohereFormatter,
      gemini: ToolFormatters::GeminiFormatter,
      mistral: ToolFormatters::MistralFormatter,
      deepseek: ToolFormatters::DeepSeekFormatter,
      xai: ToolFormatters::GrokFormatter,
      grok: ToolFormatters::GrokFormatter,
      meta: ToolFormatters::OpenAIFormatter,
      ollama: ToolFormatters::OpenAIFormatter
    }.freeze

    # Shared tool groups that run on the app's own provider, and the
    # capability each needs (Monadic::Utils::ProviderCapabilities).
    ANALYSIS_GROUP_CAPABILITIES = {
      image_analysis: :image,
      video_analysis: :video,
      audio_transcription: :audio,
      # Video and audio both: every provider with audio has video.
      media: :video
    }.freeze

    PROVIDER_WRAPPERS = {
      gemini: ->(tools) { { "function_declarations" => tools } },
      default: ->(tools) { tools }
    }.freeze

    def initialize(state, provider)
      @state = state
      @provider = provider
      @tools = []
      @formatter = FORMATTERS[provider].new
    end

    # Define a new tool

    def define_tool(name, description, &block)
      tool = ToolDefinition.new(name, description)
      tool.instance_eval(&block) if block_given?
      tool.validate_for_provider(@provider)
      @tools << tool
      tool
    end

    # Convert tools to provider-specific format

    def to_h
      internal = internal_tool_names
      @tools.reject! { |tool| internal.include?(tool.name) }
      groups = Array(@state.settings[:internal_tool_groups]).map(&:to_s)
      @state.settings[:imported_tool_groups]&.reject! { |g| groups.include?(g[:name].to_s) }
      conditional_metadata = []
      formatted_tools = @tools.map do |tool|
        formatted = @formatter.format(tool)

        if tool.visibility != :always
          conditional_metadata << {
            name: tool.name,
            description: tool.description,
            visibility: tool.visibility,
            unlock_conditions: tool.unlock_conditions,
            unlock_hint: tool.unlock_hint,
            parameters: tool.parameters,
            required: tool.required,
            enum_values: tool.enum_values,
            formatted: formatted
          }
        end

        formatted
      end

      # Merge (union), do NOT overwrite. to_h can run several times against the
      # same settings: once for the app's own `tools do` block and again for each
      # auto-injected group (library_search, file_operations), each via its own
      # ToolConfiguration. Overwriting here would drop the app's own conditional
      # tools from the PTD metadata whenever a later injection runs, silently
      # un-hiding them. Union keeps this idempotent for repeated calls on the same
      # config and cumulative across configs.
      if internal.any? && @state.settings[:progressive_tools]
        pt = @state.settings[:progressive_tools]
        pt[:all_tool_names] = Array(pt[:all_tool_names]) - internal
        pt[:always_visible] = Array(pt[:always_visible]) - internal
        pt[:conditional] = Array(pt[:conditional]).reject { |c| internal.include?(c[:name]) }
      end

      if @tools.any?
        pt = (@state.settings[:progressive_tools] ||= {})
        pt[:provider] = @provider
        pt[:all_tool_names] = Array(pt[:all_tool_names]) | @tools.map(&:name)
        pt[:always_visible] = Array(pt[:always_visible]) | @tools.select { |t| t.visibility == :always }.map(&:name)
      end

      if conditional_metadata.any?
        pt = (@state.settings[:progressive_tools] ||= {})
        pt[:conditional] = (Array(pt[:conditional]) + conditional_metadata).uniq { |c| c[:name] }
      end
      # A tool offered always (here, or by the app it is based on) is not
      # also waiting to be unlocked.
      if (pt = @state.settings[:progressive_tools]) && pt[:conditional]
        always = Array(pt[:always_visible])
        pt[:conditional] = Array(pt[:conditional]).reject { |c| always.include?(c[:name]) }
      end

      wrapper = PROVIDER_WRAPPERS[@provider] || PROVIDER_WRAPPERS[:default]
      wrapper.call(formatted_tools)
    end

    # A group imported for the app's own use only (visibility "internal"):
    # its module is included (Monadic::DSL reads internal_tool_groups), and
    # its tools are never offered, also when another import of the same group
    # came first or comes later (to_h leaves them out).
    def import_internal(group, names)
      @state.settings[:internal_tool_groups] = Array(@state.settings[:internal_tool_groups]) | [group.to_sym]
      @state.settings[:internal_tool_names] = Array(@state.settings[:internal_tool_names]) | names.map(&:to_s)
      @tools.reject! { |tool| names.include?(tool.name) }
    end

    def internal_tool_names
      Array(@state.settings[:internal_tool_names]).map(&:to_s)
    end

    # Provider-specific settings

    def provider_specific_settings
      case @provider
      when :gemini
        @state.settings[:gemini_specific] = {
          parallel_calling: true,
          safety_settings: default_safety_settings
        }
      when :anthropic
        @state.settings[:anthropic_specific] = {}
      when :cohere
        @state.settings[:cohere_specific] = {}
      when :mistral
        @state.settings[:mistral_specific] = {}
      when :deepseek
        @state.settings[:deepseek_specific] = {}
      when :xai
        @state.settings[:xai_specific] = {}
      end
    end

    # Import shared tool groups with specified visibility
    #
    # @param groups [Array<Symbol>] Tool group names (e.g., :file_operations, :web_search_tools)
    # @param visibility [String] Visibility type: "always", "conditional", "initial", or "internal"
    #   (default: "conditional"). "internal" imports the group for the app's
    #   own use (its Ruby methods, and the state and notes it declares) and
    #   never offers its tools to the model: they are not defined, and their
    #   names are kept in settings[:internal_tool_names] so the request leaves
    #   them out whatever else asks for them. With "internal", offer: names
    #   tools of the group that are offered all the same (always).
    # @param options [Hash] Additional options
    # @option options [String] :unlock_hint Custom unlock hint (overrides default)
    def import_shared_tools(*groups, visibility: "conditional", **options)
      # Track imported tool groups for UI display
      @state.settings[:imported_tool_groups] ||= []

      groups.each do |group|
        # Validate group exists
        unless MonadicSharedTools::Registry.group_exists?(group)
          raise ArgumentError, "Unknown tool group: #{group}. Available: #{MonadicSharedTools::Registry.available_groups.join(', ')}"
        end

        # An analysis group is registered only for a provider that can run it
        # itself: the agents never hand the work to another provider, so the
        # model must not be offered a tool that can only fail.
        capability = ANALYSIS_GROUP_CAPABILITIES[group.to_sym]
        if capability && !Monadic::Utils::ProviderCapabilities.supports?(capability, @provider)
          if CONFIG && CONFIG["EXTRA_LOGGING"]
            puts "[DSL] Skipping tool group '#{group}': #{@provider} has no #{capability} analysis of its own"
          end
          next
        end

        # Get tool specifications from registry
        tool_specs = MonadicSharedTools::Registry.tools_for(group)

        if visibility.to_s == "internal"
          # The tools named in offer: are still offered (always); the
          # others are kept for the app's own use.
          offered = Array(options[:offer]).map(&:to_s)
          import_internal(group, tool_specs.map(&:name) - offered)
          tool_specs.select { |spec| offered.include?(spec.name) }.each do |spec|
            next if @tools.any? { |t| t.name == spec.name }

            define_tool spec.name, spec.description do
              spec.parameters.each do |param|
                parameter param[:name], param[:type], param[:description], required: param[:required], items: param[:items],
                          enum: param[:enum]
              end
              visibility "always"
            end
          end
          next
        end

        # Define each tool in the group and count actually added tools
        added_tool_count = 0
        tool_specs.each do |spec|
          # Check if tool is already defined (prevent duplicates across groups)
          existing_tool = @tools.find { |t| t.name == spec.name }
          # Imported always where it was conditional (the app it is based
          # on reaches for it): offered from the start.
          existing_tool.offer_always! if existing_tool&.visibility == :conditional && visibility.to_s == "always"
          if existing_tool
            if CONFIG && CONFIG["EXTRA_LOGGING"]
              puts "[DSL Warning] Tool '#{spec.name}' from group '#{group}' is already defined. Skipping duplicate."
            end
            next
          end

          define_tool spec.name, spec.description do
            # Add parameters
            spec.parameters.each do |param|
              parameter param[:name], param[:type], param[:description], required: param[:required], items: param[:items],
                        enum: param[:enum]
            end

            # Set visibility
            visibility visibility

            # Add PTD configuration for conditional tools
            if visibility == "conditional"
              unlock_when tool_request: group.to_s
              unlock_hint options[:unlock_hint] || MonadicSharedTools::Registry.default_hint_for(group)
            end
          end

          added_tool_count += 1
        end

        # A group already recorded (from the app this one is based on) keeps
        # its one record, always visible once it is imported so.
        recorded = @state.settings[:imported_tool_groups].find { |g| g[:name] == group }
        if recorded
          recorded[:visibility] = visibility if visibility.to_s == "always"
          recorded[:tool_count] += added_tool_count
          ensure_request_tool_defined if visibility == "conditional"
          next
        end

        # Record tool group metadata for UI (with actual count of added tools)
        metadata = {
          name: group,
          visibility: visibility,
          tool_count: added_tool_count
        }
        @state.settings[:imported_tool_groups] << metadata

        # Ensure request_tool is defined if any conditional tools exist
        ensure_request_tool_defined if visibility == "conditional"
      end
    end

    # Sugar: declare skill groups the app can reach for mid-conversation. They are
    # imported as `conditional` (hidden until the model unlocks them via the
    # request_tool skill menu), so the app starts lean and expands on demand.
    # Pass `:safe` to include every read-only group in Registry.safe_groups.
    #
    # @example
    #   tools do
    #     reachable_skills :web_search_tools, :image_analysis
    #   end
    # @example open the whole read-only safe pool
    #   tools do
    #     reachable_skills :safe
    #   end
    def reachable_skills(*groups, **options)
      expanded = groups.flat_map do |group|
        group.to_sym == :safe ? MonadicSharedTools::Registry.safe_groups : [group]
      end.uniq
      import_shared_tools(*expanded, visibility: "conditional", **options)
    end

    private

    # Ensure request_tool is defined for PTD
    def ensure_request_tool_defined
      return if @tools.any? { |t| t.name == "request_tool" }

      define_tool "request_tool", "Request access to a locked tool by name" do
        parameter :tool_name, "string", "Name of the tool to unlock", required: true
        visibility "always"
      end
    end

    def default_safety_settings
      {
        harassment: "block_none",
        hate_speech: "block_none",
        sexually_explicit: "block_none",
        dangerous_content: "block_none"
      }
    end
  end
end
