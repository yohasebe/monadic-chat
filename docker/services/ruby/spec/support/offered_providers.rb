# frozen_string_literal: true

require_relative '../../lib/monadic/utils/model_spec'

# The code of a provider that is not offered (unsupportedProviders in
# model_spec.js) is kept; a spec of that code offers every provider for its
# examples.
module OfferedProviders
  def offer_every_provider
    allow(Monadic::Utils::ModelSpec).to receive(:unsupported_providers).and_return([])
  end
end

RSpec.configure do |config|
  config.include OfferedProviders
end
