# frozen_string_literal: true

require 'json'
require_relative '../workspace'
require_relative '../utils/shared_path_guard'

module Monadic
  module Workbench
    # The record a tool keeps in its run folder (artifacts/j_<id>/<name>)
    # of what it made there and from what, so that a later call for the same
    # thing uses the run instead of making it again. Only the chat's own
    # folder is read.
    module RunRecord
      RUN_FOLDER = /\Aj_[a-z0-9]{16}\z/

      module_function

      # The newest run of chat_id's folder whose record `name` has every
      # value of key: { job: { job_id:, path:, relative: }, record: }, or
      # nil.
      def find(chat_id, name, key)
        folder = Monadic::Workspace::Folders.lookup({ Monadic::Workspace::Chats::SESSION_KEY => chat_id })
        return nil unless folder && folder[:status] == :ready

        artifacts = File.join(folder[:relative_dir], 'artifacts')
        local = Monadic::Workspace::Folders.real_path(artifacts, :directory)
        return nil unless local

        Dir.children(local).grep(RUN_FOLDER).sort.reverse_each do |job_id|
          relative = File.join(artifacts, job_id)
          record = read(relative, name)
          next unless record && key.all? { |field, value| record[field] == value }

          path = Monadic::Workspace::Folders.real_path(relative, :directory)
          return { job: { job_id: job_id, path: path, relative: relative }, record: record } if path
        end
        nil
      rescue SystemCallError, Monadic::Workspace::Ledger::Unreadable
        nil
      end

      # The record `name` of the run folder at relative (in the shared
      # folder), or nil.
      def read(relative, name)
        path = Monadic::Workspace::Folders.real_path(File.join(relative, name))
        path ? JSON.parse(Monadic::Utils::SharedPathGuard.read_bytes!(path)) : nil
      rescue JSON::ParserError, SystemCallError, Monadic::Utils::SharedPathGuard::InvalidPath
        nil
      end

      # Writes record as `name` in job's run folder; whether it was written.
      def write(job, name, record)
        Monadic::Utils::SharedPathGuard.write_file!(File.join(job[:path], name), JSON.pretty_generate(record))
        true
      rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError, IOError
        false
      end
    end
  end
end
