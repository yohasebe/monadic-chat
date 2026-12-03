# frozen_string_literal: true

require_relative 'area'

module Monadic
  module Workbench
    # The tab of the work screen the user had in front when they sent a
    # message (its attention), fixed then: one of Area::NAMES, and in the
    # Files tab the file they had opened there, or none.
    #
    # The page sends it with the message (workbench_attention: { area,
    # item_id, version, serial }). The area must be exactly one of the
    # three words; the item is taken only when it is what the tab's
    # connection has selected on the board, at that version, of that area,
    # and (when the page names it) by that selection. A page that sends
    # none (one from before the tabs) is given the area of what its
    # connection has selected, and that item.
    module Attention
      # area: the tab's name; item_id: the item opened in it, or nil.
      Fixed = Struct.new(:area, :item_id, keyword_init: true)

      class Refused < StandardError; end

      module_function

      # The attention data (what the page sent) gives, checked against
      # board for the tab's connection: a Fixed. Refused for anything but
      # one of the three areas.
      def accept(data, board:, tab:, generation:)
        area = area_of(data) or raise Refused, 'bad_area'

        Fixed.new(area: area, item_id: item_of(data, board.selected_at(tab: tab, generation: generation), area))
      end

      # The tab's name the attention data (what the page sent) gives, or nil
      # for anything but one of the three areas.
      def area_of(data)
        area = data.is_a?(Hash) ? data['area'] : nil
        area.is_a?(String) && Area::NAMES.include?(area) ? area : nil
      end

      # The attention of a page that sends none: the area of the item its
      # connection has selected (a view of it), and that item; nil without
      # one.
      def of_selection(item)
        item && Fixed.new(area: Area.of(item), item_id: item[:id] || item['id'])
      end

      # The item the page says is opened in area, when it is the one held
      # (selected) at the version and by the selection the page names; nil
      # otherwise.
      def item_of(data, held, area)
        item_id = data['item_id']
        return nil unless held && item_id.is_a?(String) && held[:id] == item_id && held[:area] == area
        return nil unless data['version'].is_a?(String) && data['version'] == held[:version]
        return nil unless data['serial'].nil? || data['serial'] == held[:serial]

        item_id
      end
    end
  end
end
