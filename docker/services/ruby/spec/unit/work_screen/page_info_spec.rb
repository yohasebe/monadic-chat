# frozen_string_literal: true

require_relative '../../../lib/monadic/work_screen/page_info'

RSpec.describe Monadic::WorkScreen::PageInfo do
  describe '.origin' do
    it 'names the host of an http(s) address, with a port only when it is not the default' do
      expect(described_class.origin('https://user:secret@example.com/a?q=1#top')).to eq('example.com')
      expect(described_class.origin('http://example.com:8080/form')).to eq('example.com:8080')
      expect(described_class.origin('https://example.com:443/')).to eq('example.com')
    end

    it 'names nothing for any other address' do
      ['about:blank', 'data:text/html,<p>x</p>', 'file:///etc/passwd', 'javascript:alert(1)', '', nil, 'http://[bad'].each do |url|
        expect(described_class.origin(url)).to eq('')
      end
    end
  end
end
