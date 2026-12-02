# frozen_string_literal: true

require 'digest'
require_relative 'turn_trash'
require_relative '../workspace/ledger'
require_relative '../utils/environment'
require_relative '../utils/shared_path_guard'

module Monadic
  module Workbench
    # The files of what left a drawer of the work screen (Board#sweep_retired!:
    # a whiteboard state's copy and image, a page's picture) moved to the
    # chat's trash (TurnTrash), once nothing on the board or in a turn's
    # record names them. A file moves only when it is the board's own: in
    # the chat's folder, in the folder the board writes such files to, and
    # still the file written (a plain file, never through a link, of the
    # same inode, device when recorded, and bytes). Anything else stays
    # where it is. Logs only how many moved and why others stayed, never a
    # path or a title.
    module DrawerTrash
      # The folders of the chat's folder the board writes them to.
      FOLDERS = %w[whiteboards pages].freeze
      # The trash's part for them is named by the time and this.
      LABEL = 'drawer'
      # The most bytes read to check one.
      LIMIT = 64 * 1024 * 1024

      module_function

      # files: [{ 'path' (relative to the shared folder), 'sha256', 'ino',
      # and 'dev' when recorded }]. Returns how many were moved.
      def move(chat_id, files, ledger: Monadic::Workspace::Ledger.default)
        return 0 if files.empty?

        folder = ledger.workspace_for_chat(chat_id)&.dig(:relative_dir)
        return log(0, files.size, :no_folder) unless folder

        label = TurnTrash.label(LABEL)
        owned, other = files.partition { |file| own?(folder, file) }
        moved = owned.count { |file| TurnTrash.move(folder, [file['path']], label) == [file['path']] }
        log(moved, files.size - moved, other.empty? ? nil : :not_the_file)
        moved
      rescue StandardError => e
        log(0, files.size, e.class.name.split('::').last)
        0
      end

      # Whether file is one the board wrote in folder and is unchanged.
      def own?(folder, file)
        path = file['path']
        return false unless path.is_a?(String) && file['sha256'].is_a?(String) && file['ino'].is_a?(Integer)

        parts = path.delete_prefix("#{folder}/").split('/')
        return false unless path.start_with?("#{folder}/") && parts.size == 2 && FOLDERS.include?(parts.first)

        root = File.realpath(Monadic::Utils::Environment.data_path)
        Monadic::Utils::SharedPathGuard.read_file!(File.join(root, path), strict: true) do |io|
          stat = io.stat
          next false unless stat.file? && stat.ino == file['ino'] && (file['dev'].nil? || stat.dev == file['dev'])
          next false if stat.size > LIMIT

          Digest::SHA256.new.tap { |digest| digest.update(io.read(1 << 20)) until io.eof? }.hexdigest == file['sha256']
        end
      rescue SystemCallError, IOError, Monadic::Utils::SharedPathGuard::InvalidPath
        false
      end

      def log(moved, kept, reason)
        return moved unless defined?(Monadic::Utils::ExtraLogger)

        why = reason ? " (#{reason})" : ''
        Monadic::Utils::ExtraLogger.log { "[Workbench] drawer: #{moved} moved to the trash, #{kept} kept#{why}" }
        moved
      end
    end
  end
end
