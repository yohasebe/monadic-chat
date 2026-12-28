# frozen_string_literal: true

require_relative 'made'
require_relative 'draw'
require_relative 'shown'

module Monadic
  module Workbench
    # What a running reply made, told apart by its tools: each tool that ran
    # to its end settles what was made by then (ToolRun). When the user
    # stops the reply, what came after that is of the tool stopped with it.
    module Unfinished
      module_function

      # A tool of the reply request_id ran to its end.
      def settle(request_id)
        return unless request_id

        Made.settle(request_id)
        Draw.settle(request_id)
      end

      # Takes off what the stopped tool made: files go to the chat's trash,
      # files changed in place are put back, shapes are removed.
      def take_off(request_id)
        gone = Made.close_unsettled(request_id)
        Draw.close_unsettled(request_id)
        Shown.drop(request_id, gone)
      end

      # The names of what the finished tools made, changed or showed, as the text of
      # a reply that wrote none; nil when there is nothing.
      def names_of_finished(request_id)
        paths = Shown.pending(request_id) + Made.pending(request_id) + Made.pending_revisions(request_id) + Draw.pending(request_id)
        names = paths.map { |path| File.basename(path) }.uniq
        names.map { |name| "- `#{name}`" }.join("\n") unless names.empty?
      end
    end
  end
end
