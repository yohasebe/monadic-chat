# frozen_string_literal: true

require_relative 'ids'
require_relative 'chats'
require_relative 'ledger'
require_relative '../utils/environment'
require_relative '../utils/shared_path_guard'
require_relative '../utils/privacy/taint'

module Monadic
  module Workspace
    # Creates the folder a chat keeps its files in, the first time the chat
    # needs one:
    #
    #   <shared folder>/conversations/<time>_<app>_<workspace id>/
    #     inputs/     attachments as the user gave them
    #     work/       files tools work on
    #     artifacts/  files tools produce
    #
    # The time and app name are there for people browsing the folder. The
    # ledger, not the name, says which chat a folder belongs to: a renamed
    # folder is reported missing, never searched for.
    module Folders
      ROOT_DIRNAME = Monadic::Utils::SharedPathGuard::CONVERSATIONS
      SUBDIRS = %w[inputs work artifacts].freeze
      SLUG_MAX = 32

      class Unavailable < StandardError; end

      @mutex = Mutex.new

      module_function

      # Returns { workspace_id:, relative_dir:, path:, status: } for the
      # session's chat, creating the folder when the chat has none yet.
      # status is :ready, or :missing when the ledger names a folder that is
      # no longer there (it is not recreated under the same record).
      def ensure!(session, app_name:, ledger: Ledger.default, now: Time.now)
        ensure_for_chat!(Chats.current(session), app_name: app_name, ledger: ledger, now: now)
      end

      # The same for a chat id fixed earlier, e.g. when an upload started.
      # Unavailable for a tainted chat (Privacy::Taint), which keeps no files.
      def ensure_for_chat!(chat_id, app_name:, ledger: Ledger.default, now: Time.now)
        raise ArgumentError, 'invalid chat id' unless Ids.valid?(:chat, chat_id)
        raise Unavailable, 'a chat that hides words keeps no files' unless Monadic::Utils::Privacy::Taint.allows?(chat_id, :files)

        @mutex.synchronize do
          record = ledger.workspace_for_chat(chat_id)
          return describe(record) if record

          workspace_id = Ids.generate(:workspace)
          dirname = "#{now.strftime('%Y%m%d-%H%M%S')}_#{slug(app_name)}_#{workspace_id}"
          relative_dir = File.join(ROOT_DIRNAME, dirname)
          create_folder(relative_dir)
          describe(ledger.register_workspace(chat_id: chat_id, workspace_id: workspace_id,
                                             app_name: app_name, relative_dir: relative_dir,
                                             created_at: now))
        end
      end

      # The session's workspace if it has one; never creates a folder.
      def lookup(session, ledger: Ledger.default)
        chat_id = session[Chats::SESSION_KEY]
        return nil unless Ids.valid?(:chat, chat_id)

        record = ledger.workspace_for_chat(chat_id)
        record && describe(record)
      end

      def slug(app_name)
        text = app_name.to_s.gsub(/([a-z0-9])([A-Z])/, '\1-\2').downcase
        text = text.gsub(/[^a-z0-9]+/, '-').gsub(/\A-+|-+\z/, '')[0, SLUG_MAX].sub(/-+\z/, '')
        text.empty? ? 'chat' : text
      end

      def describe(record)
        path = File.join(Monadic::Utils::Environment.data_path, record[:relative_dir])
        status = real_path(record[:relative_dir], :directory) ? :ready : :missing
        { workspace_id: record[:workspace_id], relative_dir: record[:relative_dir], path: path, status: status }
      end

      # The real local path of relative (a path the ledger recorded under the
      # shared folder) if it is exactly there: the right kind of entry,
      # reached without a link at any level. nil otherwise. The chat folders
      # can be rewritten by code in the Python container, so every read and
      # write of them goes through this, not only the first one.
      def real_path(relative, kind = :file)
        return nil if relative.to_s.empty? || relative.start_with?('/') || relative.split('/').include?('..')

        return nil if Monadic::Utils::SharedPathGuard.package_path?(relative)

        expected = File.join(File.realpath(Monadic::Utils::Environment.data_path), relative)
        return nil unless File.realpath(expected) == expected

        stat = File.lstat(expected)
        ok = kind == :directory ? stat.directory? : stat.file?
        ok ? expected : nil
      rescue SystemCallError
        nil
      end

      # Made new, with its subfolders, through folders opened without
      # following a link (SharedPathGuard), so a link planted at
      # conversations/ or swapped in meanwhile cannot send it elsewhere.
      def create_folder(relative_dir)
        data_root = File.realpath(Monadic::Utils::Environment.data_path)
        guard = Monadic::Utils::SharedPathGuard
        guard.mkdir_p!(File.join(data_root, ROOT_DIRNAME), strict: true)
        guard.make_dir!(File.join(data_root, relative_dir), children: SUBDIRS, strict: true)
      rescue Monadic::Utils::SharedPathGuard::InvalidPath
        raise Unavailable, "#{ROOT_DIRNAME}/ in the shared folder is not a plain folder"
      rescue Errno::ENOENT, Errno::EACCES, Errno::EEXIST, Errno::ENOTDIR => e
        raise Unavailable, "could not create the chat folder (#{e.class.name.split('::').last})"
      end
    end
  end
end
