# frozen_string_literal: true

require 'set'
require_relative 'area'

module Monadic
  module Workbench
    # What an app lets the AI do with the work screen (its MDSL `desk`
    # block): the most it is offered. The user's own buttons do not depend
    # on it. Each setting governs a kind of item:
    #   browser     :operate (look at the chat's browser, open addresses,
    #               press links and buttons, scroll, go back and forward)
    #               | :look (look at it only) | :off
    #   whiteboard  :draw (draw and look) | :look | :off
    #   files       true (files, images, PDFs, Library items: show, put,
    #               point, look, put away, find) | false
    # and the sources the AI can read beside the work screen:
    #   help        true (Monadic Chat's manual: search_manual,
    #               read_manual_page) | false
    #   wikipedia   true (search_wikipedia, read_wikipedia_article) | false
    # and a second opinion from another provider:
    #   second_opinion  true (offer_second_opinion, ask_second_opinion) | false
    # and the analysis of a video or audio file of the Files area:
    #   media       true (analyze_media, and measure_music and
    #               critique_music in an app that imports their groups) |
    #               false; closed too while files is false
    # and an editable diagram made as a file of the Files area:
    #   diagrams    true (preview_drawio, preview_mermaid,
    #               render_syntax_tree and generate_concept_diagram, in an
    #               app that imports their groups) | false; closed too
    #               while files is false
    # and the commands and code the AI runs, shown in the terminal tab:
    #   terminal    true (run_code, run_bash_command and the parallel runs,
    #               in an app that imports their groups) | false
    # An app without the block has DEFAULTS. Tools closed for the chat
    # (ProgressiveToolManager.closed_tool_names) are read together with
    # these, so the desk only narrows what is offered.
    module Desk
      VALUES = {
        browser: %i[operate look off],
        whiteboard: %i[draw look off],
        files: [true, false],
        help: [true, false],
        wikipedia: [true, false],
        second_opinion: [true, false],
        media: [true, false],
        diagrams: [true, false],
        terminal: [true, false]
      }.freeze
      DEFAULTS = { browser: :operate, whiteboard: :draw, files: true, help: true, wikipedia: true,
                   second_opinion: true, media: true, diagrams: true, terminal: true }.freeze
      # The shared tool groups (MonadicSharedTools::Registry) each source
      # setting governs.
      SOURCE_GROUPS = { help: %i[manual], wikipedia: %i[wikipedia], second_opinion: %i[second_opinion],
                        media: %i[media music_features music_critique music_examples backing_track], diagrams: %i[drawio mermaid syntax_tree tikz],
                        terminal: %i[python_execution parallel_python_execution notebooks] }.freeze
      # The groups whose results are files of the Files area.
      FILE_GROUPS = %i[notebooks media music_features music_critique music_examples backing_track drawio mermaid syntax_tree tikz image_creation image_creation_xai
                       image_creation_gemini image_creation_meta speech_file video_creation_gemini video_creation_xai video_creation_meta
                       music_creation_gemini].freeze

      DRAW = 'draw_on_whiteboard'
      LOOK = 'look_at_workbench'
      FILE_TOOLS = %w[show_on_workbench put_on_workbench point_at_workbench put_away_on_workbench
                      find_on_workbench].freeze

      # What a refused use of an item says.
      NOT_IN_THIS_APP = 'this app does not let you use that kind of item on the work screen'

      module_function

      # The FILE_TOOLS the requests of session's chat offer its model
      # (BaseVendorHelper#offer_tools!).
      def offered_file_tools(session)
        app = Monadic::OnlyTools.app_of(session)
        settings = Monadic::OnlyTools.settings_of(app) or return []
        params = session[:parameters]
        guard = Monadic::Utils::ToolDispatchGuard
        left_out = Monadic::Utils::ProgressiveToolManager.withheld_tool_names(session, app: app).to_a +
                   Monadic::Utils::ModelSpec.withheld_tools(settings[:provider] || settings['provider'], params['model'] || params[:model])
        FILE_TOOLS & (guard.offered_names(settings[:tools] || settings['tools']).to_a - left_out)
      end

      # The settings of a `desk` block (key => value, as written) with the
      # defaults for those not written, or a ConfigurationError naming the
      # app, the setting and the values it takes.
      def resolve(app_name, declared)
        declared.each do |key, value|
          allowed = VALUES[key]
          unless allowed
            raise MonadicDSL::ConfigurationError,
                  "App '#{app_name}': desk has no setting '#{key}' (settings: #{VALUES.keys.join(', ')})."
          end
          next if allowed.include?(value)

          raise MonadicDSL::ConfigurationError,
                "App '#{app_name}': desk #{key} must be one of #{allowed.map(&:inspect).join(', ')} (got #{value.inspect})."
        end
        DEFAULTS.merge(declared)
      end

      # The desk of the app named app_name (an APPS key), or DEFAULTS.
      def for_app(app_name)
        app = defined?(APPS) && app_name ? APPS[app_name.to_s] : nil
        settings = app.respond_to?(:settings) ? app.settings : nil
        declared = settings.respond_to?(:[]) ? (settings[:desk] || settings['desk']) : nil
        declared.is_a?(Hash) ? DEFAULTS.merge(declared.to_h { |key, value| [key.to_sym, value] }) : DEFAULTS
      end

      # The desk of the app session's chat runs.
      def for_session(session)
        params = session.respond_to?(:[]) ? session[:parameters] : nil
        for_app(params.respond_to?(:[]) ? (params['app_name'] || params[:app_name]) : nil)
      end

      def default?(desk)
        desk == DEFAULTS
      end

      # The tools desk does not offer: of the work screen, and of the
      # sources it leaves out.
      def closed_tool_names(desk)
        return Set.new if default?(desk)

        closed = Set.new
        closed << DRAW unless desk[:whiteboard] == :draw
        closed.merge(group_tool_names(:browser)) unless desk[:browser] == :operate
        closed.merge(FILE_TOOLS) unless desk[:files]
        closed << LOOK unless desk[:browser] != :off || desk[:whiteboard] != :off || desk[:files]
        SOURCE_GROUPS.each { |key, groups| groups.each { |group| closed.merge(group_tool_names(group)) } unless desk[key] }
        FILE_GROUPS.each { |group| closed.merge(group_tool_names(group)) } unless desk[:files]
        closed
      end

      def group_tool_names(group)
        require_relative '../shared_tools/registry'
        MonadicSharedTools::Registry::TOOL_GROUPS.fetch(group)[:tools].map { |tool| tool[:name].to_s }
      end

      # Which setting governs item (a board item, or an item as observed):
      # its Area.
      def area_of(item)
        Area.of(item).to_sym
      end

      # Whether desk lets the AI read or use item.
      def allows?(desk, item)
        area_allowed?(desk, area_of(item))
      end

      # Whether desk lets the AI read or use the items of area (an Area
      # name, as a String or a Symbol).
      def area_allowed?(desk, area)
        case area.to_s
        when Area::BROWSER then desk[:browser] != :off
        when Area::WHITEBOARD then desk[:whiteboard] != :off
        when Area::FILES then desk[:files] == true
        when Area::TERMINAL then desk[:terminal] == true
        else false
        end
      end
    end
  end
end
