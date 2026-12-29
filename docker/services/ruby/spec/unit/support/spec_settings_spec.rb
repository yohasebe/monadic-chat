# frozen_string_literal: true

require 'spec_helper'
require 'tempfile'

RSpec.describe SpecSettings do
  it 'takes the settings as the server does, and no reference to a key, however it is written' do
    Tempfile.create('env') do |file|
      file.write(<<~SETTINGS)
        PLAIN_API_KEY=a-key
        QUOTED_API_KEY="another key"
        A_API_KEY=op://Vault/Item/field
        B_API_KEY="op://Vault/Item/field"
        C_API_KEY='op://Vault/Item/field'
        D_API_KEY=\u201Cop://Vault/Item/field\u201D
        EXTRA_LOGGING=true
      SETTINGS
      file.flush
      expect(described_class.of(file.path)).to eq('PLAIN_API_KEY' => 'a-key', 'QUOTED_API_KEY' => 'another key')
    end
  end
end
