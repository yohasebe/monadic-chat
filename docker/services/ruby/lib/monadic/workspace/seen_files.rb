# frozen_string_literal: true

require 'digest'

module Monadic
  module Workspace
    # The files of chats as the model last read or wrote them, by their path
    # from the shared folder. A file written anew as a whole is compared with
    # it, so that nothing the user changed since is lost. Kept in memory: a
    # file that is not here is read again first.
    module SeenFiles
      LIMIT = 1000
      LOCK = Mutex.new
      DIGESTS = {}

      module_function

      def note(path, text)
        LOCK.synchronize do
          DIGESTS.delete(path)
          DIGESTS[path] = digest(text)
          DIGESTS.shift if DIGESTS.length > LIMIT
        end
      end

      # Whether text is what the model saw at path.
      def seen?(path, text)
        LOCK.synchronize { DIGESTS[path] == digest(text) }
      end

      def digest(text)
        Digest::SHA256.digest(text.b)
      end
      private_class_method :digest
    end
  end
end
