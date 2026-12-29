# frozen_string_literal: true

require_relative '../../lib/monadic/utils/env_file'
require_relative '../../lib/monadic/utils/secret_references'

# The user's settings file as a test run takes it: read as the server reads
# it, without what a run must not have.
module SpecSettings
  # A 1Password reference is not a key. The app resolves it on the host; the
  # specs do not, so it is left out, however it is written, rather than sent
  # to a provider as a key. Specs that need the key then skip as if it were
  # unset. The user's extra logging is for the app: on, it stays on for the
  # whole run (the logger remembers its first answer).
  def self.of(path)
    references = Monadic::Utils::SecretReferences
    Monadic::Utils::EnvFile.accepted(path).reject do |key, value|
      value.nil? || value.empty? || key == 'EXTRA_LOGGING' ||
        references.reference?(value) || references.malformed_reference?(key, value)
    end
  end
end
