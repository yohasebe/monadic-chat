# frozen_string_literal: true

require 'digest'
require_relative '../workspace/ledger'
require_relative '../workspace/folders'
require_relative '../utils/shared_path_guard'
require_relative 'turn_trash'

module Monadic
  module Workbench
    # A file the user uploaded from their computer onto the work screen
    # (Workspace::Attachments, a new file in the chat's inputs/ folder),
    # taken off again in the same turn before it was sent: the copy is
    # moved to the chat's trash (TurnTrash: <chat folder>/trash/<label>/
    # inputs/<name>), as what a deleted reply made is. Anything else is
    # never moved here.
    #
    # The item is marked only when the upload's item is made
    # (Channel.open_attachment, from the ledger's record); what is checked
    # when it goes is the ledger's record (written by the upload alone), so
    # a mark on another item, or a record edited, deletes nothing. The
    # board's lock is held (Board#user_operation!): a send decides first or
    # not at all.
    module UploadCopy
      module_function

      # The mark for the item of attachment (the ledger's record), or nil
      # when the record does not say the upload made the file.
      def mark(record)
        return nil unless record.is_a?(Hash) && record[:status] == 'ready'
        return nil unless record[:dev].is_a?(Integer) && record[:ino].is_a?(Integer)

        { 'attachment_id' => record[:attachment_id], 'path' => record[:relative_path], 'sha256' => record[:sha256] }
      end

      # Moves the upload copy of item (taken off; others: the items left on
      # the board) to the chat's trash when every check holds; otherwise
      # keeps it where it is. Returns whether it was moved. Logs only the
      # fact or the reason, never a name or a path.
      def discard(chat_id, item, others, ledger: Monadic::Workspace::Ledger.default)
        reason = refusal(chat_id, item, others, ledger)
        if reason
          log("kept (#{reason})")
          return false
        end

        moved = dispose(chat_id, item.dig('upload', 'path'), ledger)
        log(moved ? 'moved to the trash' : 'kept (not moved)')
        moved
      rescue StandardError => e
        log("kept (#{e.class})")
        false
      end

      # The one place the copy goes: into the chat's trash, through the
      # trash's own guard (only what is inside the chat's folder, never a
      # link, never a folder of its own making).
      def dispose(chat_id, path, ledger)
        folder = ledger.workspace_for_chat(chat_id)[:relative_dir]
        TurnTrash.move(folder, [path], TurnTrash.label(LABEL)) == [path]
      end

      # The trash's part for these copies is named by the time and this.
      LABEL = 'removed-upload'

      # Why the copy stays (a symbol), or nil when it may go.
      def refusal(chat_id, item, others, ledger)
        flag = item['upload']
        return :not_marked unless flag.is_a?(Hash)

        record = ledger.attachment(flag['attachment_id'].to_s)
        return :no_record unless record && record[:chat_id] == chat_id && mark(record)

        path = record[:relative_path].to_s
        return :not_recorded unless flag['path'] == path && item.dig('file', 'path') == path
        return :not_recorded unless flag['sha256'] == record[:sha256]
        return :elsewhere unless in_inputs?(chat_id, path, ledger)
        return :referenced if referenced?(path, flag['attachment_id'], others)

        identical?(path, record) ? nil : :changed
      end

      # Inside the chat's own inputs/ folder, as its ledger names it.
      def in_inputs?(chat_id, path, ledger)
        workspace = ledger.workspace_for_chat(chat_id)
        workspace && File.dirname(path) == File.join(workspace[:relative_dir], 'inputs')
      end

      # Another item names the same file or the same upload.
      def referenced?(path, attachment_id, others)
        others.any? do |other|
          other.dig('file', 'path') == path || other.dig('artifact', 'path') == path ||
            other.dig('upload', 'attachment_id') == attachment_id || other.dig('file', 'attachment_id') == attachment_id
        end
      end

      # The file at path is the one the upload made: reached with no link
      # on the way, a regular file, the same device and inode, the same
      # bytes.
      def identical?(path, record)
        full = Monadic::Workspace::Folders.real_path(path) or return false
        File.open(full, File::RDONLY | File::NOFOLLOW) do |file|
          stat = file.stat
          return false unless stat.file? && stat.dev == record[:dev] && stat.ino == record[:ino]

          Digest::SHA256.new.tap { |digest| digest.update(file.read(1 << 20)) until file.eof? }.hexdigest == record[:sha256]
        end
      rescue SystemCallError
        false
      end

      def log(what)
        Monadic::Utils::ExtraLogger.log { "[Workbench] upload copy #{what}" } if defined?(Monadic::Utils::ExtraLogger)
      end
    end
  end
end
