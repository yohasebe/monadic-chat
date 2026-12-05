# frozen_string_literal: true

require_relative 'board'
require_relative 'file_item'
require_relative 'area'
require_relative '../workspace/attachments'

module Monadic
  module Workbench
    # The file of an item of the work screen a tool reads as it is (a
    # video, an audio file, a MIDI file, a text file), named by the model with the item's
    # id: of a kind the tool takes, and still the version on the work
    # screen. A file the user put on the work screen is an attachment of the
    # chat and is given as its record (Attachments.resolve!, checked as
    # unchanged), for the tool's own way with attachments; a file opened
    # from the shared folder is given as its path there.
    module MediaItem
      # Why the item is not read (the message says it).
      class Refused < StandardError; end

      module_function

      # What a board item's id looks like (Board makes them with
      # SecureRandom.hex(10)).
      ID = /\Ai_[0-9a-f]{20}\z/
      NOT_ON_SCREEN = 'that item is not on the work screen now'
      CHANGED = 'the file changed after it was put on the work screen; open it again'
      NOT_PLACED_BY_USER = 'only a file the user put on the work screen is analysed; ask the user to put it there'

      # { record: } or { path: } of the item item_id on workbench's work
      # screen, when it is one of kinds ('video', 'audio', 'midi', 'text').
      def resolve(workbench, item_id, kinds:)
        found(workbench, item_id, kinds: kinds).slice(:record, :path)
      end

      # resolve's answer with what the item is: kind:, name: and sha256: of
      # its file. placed_by_user: only an item the user brought onto the
      # work screen (placer), and only an id shaped like a board item's,
      # looked at before the board is read.
      def found(workbench, item_id, kinds:, placed_by_user: false)
        raise Refused, 'there is no work screen for this reply' unless workbench
        raise Refused, NOT_ON_SCREEN if placed_by_user && !item_id.to_s.match?(ID)

        board = Board.existing(workbench.chat_id)
        item = board&.item(item_id.to_s) or raise Refused, NOT_ON_SCREEN
        raise Refused, Board::PUT_AWAY if item['place'] == 'stash'
        raise Refused, 'that item is of the browser or the whiteboard, not a file' unless Area.of(item) == Area::FILES
        raise Refused, NOT_PLACED_BY_USER if placed_by_user && placer(item) != 'user'

        file = item['file'] or raise Refused, 'that item is not a file'
        kind = kind_of(file)
        raise Refused, "that item is not #{kinds.join(' or ')}" unless kinds.include?(kind)
        raise Refused, CHANGED unless FileItem.same_version?(file)

        about = { kind: kind, name: file['name'] || File.basename(file['path'].to_s), sha256: file['sha256'] }
        id = file['attachment_id']
        return about.merge(path: file['path']) unless id

        record = Monadic::Workspace::Attachments.resolve!(chat_id: workbench.chat_id, attachment_id: id)
        raise Refused, CHANGED unless record[:sha256] == file['sha256']

        about.merge(record: record)
      rescue Monadic::Workspace::Attachments::Unusable => e
        raise Refused, e.message
      end

      # Who first brought item onto the work screen: the actor of its
      # origin, kept when it was placed and not changed by later moves (the
      # board's `by` follows each move); an item kept without one has its
      # `by`.
      def placer(item)
        actor = item.dig('origin', 'actor').to_s
        actor.empty? ? item['by'].to_s : actor
      end

      # 'video', 'audio', 'midi' or 'text': what a file item is, by what
      # the work screen made of it (a kind it plays or shows as text, or
      # the type of one it holds).
      def kind_of(file)
        return file['preview'] if %w[video audio text].include?(file['preview'])

        type = file['content_type'].to_s
        return 'midi' if type == 'audio/midi'
        return 'video' if type.start_with?('video/')

        'audio' if type.start_with?('audio/')
      end
    end
  end
end
