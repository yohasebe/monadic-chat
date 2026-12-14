# frozen_string_literal: true

require_relative '../workspace/shared_folder_preview'

module Monadic
  module Workbench
    # Which part of the work screen an item belongs to: 'files', 'whiteboard'
    # or 'browser' (a tab of the work screen, and the setting of the app's
    # Desk that governs it). It follows where the item came from and what it
    # is for, not what it is now: a page of the chat's browser stays a
    # browser's when its picture makes it an image, and a whiteboard's copy
    # stays the whiteboard's when it is painted.
    #
    #   browser     the chat's browser; a page a turn left of it (waiting
    #               for its picture, pictured, or a link)
    #   whiteboard  a whiteboard file (open, kept as it was, a turn's copy);
    #               a copy made an image
    #   files       everything else: files, images, Library entries
    #
    # The board keeps each item's area with it (AREA), set when it is
    # placed; an item kept before that is given its area when read (fill!).
    # Views of items carry it too, and turn records read without it are given
    # it from the view.
    module Area
      AREA = 'area'
      NAMES = %w[files whiteboard browser].freeze
      FILES, WHITEBOARD, BROWSER = NAMES
      # The tabs of the work screen: the areas, and the terminal, which
      # holds no items (Terminal).
      TERMINAL = 'terminal'
      TABS = (NAMES + [TERMINAL]).freeze

      module_function

      # The area of item: a board item, a view of one (either kind of key),
      # or an event's item.
      def of(item)
        kept = field(item, AREA).to_s
        return kept if NAMES.include?(kept)

        kind = field(item, 'kind').to_s
        return BROWSER if %w[browser page].include?(kind) || field(item, 'page').is_a?(Hash)
        return WHITEBOARD if field(item, 'board_source') || field(field(item, 'origin'), 'source').to_s == 'whiteboard'
        return WHITEBOARD if kind == 'file' && whiteboard_file?(item)
        # A turn's copy that is no page is a whiteboard's (a view of one
        # painted names no board).
        return WHITEBOARD if field(item, 'turn_copy')

        FILES
      end

      # Gives each item of items (a Hash by id, or a list) that has no area
      # its area. Items with one keep it.
      def fill!(items)
        list = items.is_a?(Hash) ? items.values : Array(items)
        list.each { |item| item[AREA] = of(item) if item.is_a?(Hash) && !NAMES.include?(item[AREA]) }
        items
      end

      def whiteboard_file?(item)
        file = field(item, 'file')
        path = file.is_a?(Hash) ? field(file, 'path') : field(item, 'path')
        return field(item, 'render') == 'whiteboard' if path.nil?

        Monadic::Workspace::SharedFolderPreview.render_for(path.to_s) == 'whiteboard'
      end

      def field(hash, key)
        return nil unless hash.is_a?(Hash)

        hash.key?(key) ? hash[key] : hash[key.to_sym]
      end
    end
  end
end
