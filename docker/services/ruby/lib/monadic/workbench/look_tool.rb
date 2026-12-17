# frozen_string_literal: true

module Monadic
  module Workbench
    # The words of look_at_workbench that its definitions share (typed
    # replies and live voice), in one place.
    module LookTool
      # The item parameter.
      ITEM_PARAM = "An item's id from the work screen observation (its items and changes), or \"whiteboard\" or " \
                   '"browser" for the one open in that tab: look at that item, whether the user has it in front or ' \
                   'not. Default: what the user has in front (the file opened in the files tab, or the whiteboard or ' \
                   'the browser when that tab is in front); with no file opened, the files on the desk are listed ' \
                   "instead. An item the user does not have in front is read whole (a whiteboard's shapes and texts, " \
                   'without its picture). A put-away item is not read: bring it into Now first (show_on_workbench ' \
                   'with its item).'
      # What the description says of a notebook, and the parameters that
      # name its cells.
      NOTEBOOK_HINT = 'A Jupyter notebook is given by its cells, numbered as the work screen numbers them, with what ' \
                      'their last runs left: the cells in view, all of them, or first_cell to last_cell.'
      FIRST_CELL = 'For a Jupyter notebook: the first cell to read, by its number (scope is then not used)'
      LAST_CELL = 'For a Jupyter notebook: the last cell to read (to the end when left out)'
      # What the description adds about the observation's changes.
      CHANGES_HINT = "When the observation's changes say the user placed or drew on an item and your answer depends " \
                     'on what it shows, look at it first (item: its id); never guess what it shows.'

      module_function

      # The cells named by a call's arguments, as Look.run takes them: a
      # number may come as text.
      def cells(first, last)
        [first, last].map { |value| value.to_s.match?(/\A\d{1,6}\z/) ? value.to_i : nil }
      end
    end
  end
end
