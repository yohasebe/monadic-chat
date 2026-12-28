# frozen_string_literal: true

require 'spec_helper'
require 'monadic/utils/help_embeddings'
require_relative '../../../lib/monadic/shared_tools/manual'

# Monadic Chat's manual for the AI: search_manual and read_manual_page read
# the installed Help index, the public pages only, within limits that hold
# for every provider.
RSpec.describe MonadicSharedTools::Manual do
  # A store that answers every read with all it holds, whatever filter it
  # is given (the tools must not rely on the filter alone), except a
  # passage list asked for by document.
  let(:store_class) do
    Class.new do
      def initialize(docs, items)
        @docs = docs
        @items = items
      end

      def search(collection:, limit:, **)
        @items.first(limit).map { |item| item.merge('score' => 0.9) }
      end

      def retrieve_points(collection:, ids:)
        ids.filter_map { |id| @docs.find { |doc| doc['id'] == id } }
      end

      def scroll(collection:, filter: nil, **)
        return { points: @docs, next: nil } if collection == 'help_docs'

        wanted = Array(filter&.dig(:must)).find { |clause| clause[:key] == 'doc_id' }&.dig(:match, :value)
        { points: @items.select { |item| wanted.nil? || item.dig('payload', 'doc_id') == wanted }, next: nil }
      end
    end
  end

  def doc(id, path, internal: false, title: path)
    { 'id' => id, 'payload' => { 'title' => title, 'file_path' => path, 'section' => 'guide', 'is_internal' => internal } }
  end

  def item(id, doc_id, text, position: 0, internal: false)
    { 'id' => id, 'payload' => { 'doc_id' => doc_id, 'text' => text, 'position' => position, 'heading' => 'H',
                                 'is_internal' => internal } }
  end

  let(:docs) do
    [doc(1, 'basic-usage/basic-apps.md'), doc(2, 'reference/configuration.md'), doc(9, 'internal/secret.md', internal: true),
     doc(3, 'README.md')]
  end
  let(:items) do
    [item(10, 1, 'Apps one.', position: 0), item(11, 1, 'Apps two.', position: 1), item(12, 1, 'Apps three.', position: 2),
     item(90, 9, 'INTERNAL NOTE'), item(20, 2, 'Configuration.'), item(91, 1, 'INTERNAL PASSAGE', position: 3, internal: true)]
  end
  let(:db) { HelpEmbeddings.new(vector_store: store_class.new(docs, items), embeddings: double(embed_query: [0.1])) }
  let(:state) { 'installed' }
  let(:installation) { instance_double(Monadic::Help::Installation) }
  let(:host) { Object.new.extend(described_class::Tools) }
  let(:session) { {} }

  before do
    allow(Monadic::Help).to receive(:installation).and_return(installation)
    allow(installation).to receive(:with_search) { |&block| block.call(db, state) }
  end

  def with_debug_mode
    saved = ENV.fetch('DEBUG_MODE', nil)
    ENV['DEBUG_MODE'] = 'true'
    yield
  ensure
    saved.nil? ? ENV.delete('DEBUG_MODE') : ENV['DEBUG_MODE'] = saved
  end

  def in_message(id = 'r_1', &block)
    Monadic::Workspace::RequestContext.with(Monadic::Workspace::RequestContext.new(chat_id: 'c_1', request_id: id), &block)
  end

  describe 'search_manual' do
    it 'returns passages with the path and the address the server makes, at most two of a page' do
      result = in_message { host.search_manual(query: 'apps', session: session) }
      paths = result[:results].map { |r| r[:path] }
      expect(paths.count('basic-usage/basic-apps.md')).to eq(2)
      expect(result[:results].first).to include(title: 'basic-usage/basic-apps.md', heading: 'H', text: 'Apps one.',
                                                url: 'https://yohasebe.github.io/monadic-chat/#/basic-usage/basic-apps')
      expect(result[:index]).to eq('installed')
    end

    it 'says when a newer index is bundled' do
      allow(installation).to receive(:with_search) { |&block| block.call(db, 'update_available') }
      expect(in_message { host.search_manual(query: 'apps', session: session) }[:index]).to eq('update_available')
    end

    it 'keeps the pages asked for within the most it returns and the characters within the limit' do
      long = Array.new(20) { |i| item(100 + i, 200 + i, 'x' * 3000) }
      many = Array.new(20) { |i| doc(200 + i, "page#{i}.md") }
      wide = HelpEmbeddings.new(vector_store: store_class.new(many, long), embeddings: double(embed_query: [0.1]))
      allow(installation).to receive(:with_search) { |&block| block.call(wide, state) }
      expect(wide).to receive(:find_closest_text_multi)
        .with('pages', chunks_per_result: 2, top_n: described_class::MAX_LIMIT, include_internal: false).and_call_original

      result = in_message { host.search_manual(query: 'pages', limit: 50, session: session) }
      expect(result[:results].sum { |r| r[:text].length }).to eq(described_class::RESULT_CHARS)
      expect(result[:results].map { |r| r[:path] }.uniq.size).to be <= described_class::MAX_LIMIT
    end

    it 'never returns an internal document or passage, and returns the same with DEBUG_MODE on' do
      plain = in_message('r_1') { host.search_manual(query: 'notes', session: session) }
      debug = with_debug_mode { in_message('r_2') { host.search_manual(query: 'notes', session: session) } }
      expect(debug).to eq(plain)
      expect(plain.to_json).not_to include('INTERNAL', 'internal/secret.md')
    end

    it 'searches at most three times per message, answers a repeated query with a notice, and starts again with the next message' do
      in_message('r_1') do
        expect(host.search_manual(query: 'one', session: session)).to have_key(:results)
        expect(host.search_manual(query: 'ONE ', session: session)).to include(notice: 'duplicate_query_skipped', results: [])
        expect(host.search_manual(query: 'two', session: session)).not_to have_key(:notice)
        expect(host.search_manual(query: 'three', session: session)).not_to have_key(:notice)
        expect(host.search_manual(query: 'four', session: session)).to include(notice: 'search_limit_reached')
      end
      expect(in_message('r_2') { host.search_manual(query: 'one', session: session) }).not_to have_key(:notice)
      expect(installation).to have_received(:with_search).exactly(4).times
    end

    it 'searches again for a query that failed, within the limit' do
      failing = true
      allow(installation).to receive(:with_search) do |&block|
        raise Monadic::Help::Installation::Unavailable.new(state: 'installing', reason: 'x') if failing

        block.call(db, state)
      end
      in_message('r_1') do
        expect(host.search_manual(query: 'one', session: session)).to have_key(:error)
        failing = false
        expect(host.search_manual(query: 'one', session: session)[:results]).not_to be_empty
        expect(host.search_manual(query: 'one', session: session)).to include(notice: 'duplicate_query_skipped')
        host.search_manual(query: 'two', session: session)
        expect(host.search_manual(query: 'three', session: session)).to include(notice: 'search_limit_reached')
      end
    end

    it 'says how to install the index when it cannot be searched' do
      allow(installation).to receive(:with_search)
        .and_raise(Monadic::Help::Installation::Unavailable.new(state: 'not_installed', reason: 'private details'))
      result = in_message { host.search_manual(query: 'apps', session: session) }
      expect(result).to include(code: 'help_database_unavailable', action: { label: 'Help Data', where: 'Settings > Actions' })
      expect(result.to_json).not_to include('private details')
    end
  end

  describe 'read_manual_page' do
    it 'reads a page by its path, a part at a time, without the text passages repeat' do
      overlapping = [item(30, 4, "#{'a' * 7000} shared tail"), item(31, 4, "shared tail #{'b' * 7000}", position: 1)]
      paged = HelpEmbeddings.new(vector_store: store_class.new([doc(4, 'long.md')], overlapping), embeddings: double)
      allow(installation).to receive(:with_search) { |&block| block.call(paged, state) }

      first = host.read_manual_page(path: 'long.md')
      expect(first[:text].length).to eq(described_class::PAGE_CHARS)
      expect(first).to include(title: 'long.md', path: 'long.md', url: 'https://yohasebe.github.io/monadic-chat/#/long',
                               next_offset: described_class::PAGE_CHARS)
      rest = host.read_manual_page(path: 'long.md', offset: first[:next_offset])
      expect(rest[:next_offset]).to be_nil
      expect((first[:text] + rest[:text]).scan('shared tail').size).to eq(1)
    end

    it 'reads only a path the installed index holds, exactly as it holds it' do
      expect(host.read_manual_page(path: 'basic-usage/basic-apps.md')[:text]).to include('Apps one.', 'Apps three.')
      ['docs/basic-usage/basic-apps.md', './basic-usage/basic-apps.md', 'basic-usage/../basic-usage/basic-apps.md',
       'BASIC-USAGE/basic-apps.md', 'basic-usage/basic-apps', ' basic-usage/basic-apps.md', '/etc/passwd',
       '../../config/env', 'basic-apps.md', 'apps.md', '', 'reference/configuration'].each do |path|
        expect(host.read_manual_page(path: path)).to eq(error: 'This page is not in the manual. Use a path that search_manual returned.')
      end
    end

    it 'refuses an internal page and leaves out an internal passage, with DEBUG_MODE on too' do
      with_debug_mode do
        expect(host.read_manual_page(path: 'internal/secret.md')).to have_key(:error)
        expect(host.read_manual_page(path: 'basic-usage/basic-apps.md')[:text]).not_to include('INTERNAL')
      end
    end
  end

  describe 'the passages of a search' do
    def row(path, text, metadata = {})
      { file_path: path, title: path, heading: 'H', text: text, metadata: metadata }
    end

    it "gives every page's nearest passage before the second ones, with where it is in its page" do
      rows = [row('a.md', 'a1', { 'offset' => 40, 'anchor' => 'top' }), row('a.md', 'a2'), row('a.md', 'a3'), row('b.md', 'b1')]
      results = described_class.passages(rows, 5)
      expect(results.map { |r| r[:text] }).to eq(%w[a1 b1 a2])
      expect(results.first).to include(offset: 40, url: end_with('#/a?id=top'))
    end

    it 'joins a page by the lengths the index gives, not by letters that happen to match' do
      parts = [['abc', nil], ['cde', 0], ['def', 2], ['new', nil]].each_with_index.map do |(text, overlap), i|
        { text: text, metadata: { 'offset' => i, 'overlap' => overlap }.compact }
      end
      expect(described_class.page_text(parts)).to eq("abccdef\n\nnew")
    end
  end

  describe 'the address of a page' do
    it 'is made on the server from a path of the manual only' do
      expect(described_class.url_for('README.md')).to eq('https://yohasebe.github.io/monadic-chat/#/')
      expect(described_class.url_for('faq/faq-basics.md')).to eq('https://yohasebe.github.io/monadic-chat/#/faq/faq-basics')
      expect(described_class.url_for('CHANGELOG.md')).to eq('https://yohasebe.github.io/monadic-chat/#/changelog')
      expect(described_class.url_for('faq/faq-basics.md', 'keys')).to end_with('#/faq/faq-basics?id=keys')
      expect(described_class.url_for('faq/faq-basics.md', 'a"b')).to end_with('#/faq/faq-basics')
      ['../x.md', 'javascript:alert(1).md', 'a b.md', 'x.html'].each { |path| expect(described_class.url_for(path)).to be_nil }
    end
  end

  describe 'the names of the interface' do
    let(:items) do
      [item(10, 1, 'Turn on `Easy submit`, or open **Settings > Actions**. `Not a name` and Speech Input stay.'),
       item(20, 2, 'No names here.', position: 0)]
    end

    before { allow(installation).to receive(:with_search).and_yield(db, state) }

    def names_in(language)
      session = { parameters: { 'ui_language' => language } }
      [host.search_manual(query: 'submit', session: session), host.read_manual_page(path: 'basic-usage/basic-apps.md', session: session)]
        .map { |result| result[:interface_names] }
    end

    it 'come with a passage and a page, as the user sees the ones written in it' do
      table = described_class.interface_names['ja']
      expect(names_in('ja')).to all(eq(table.slice('Easy submit', 'Settings', 'Actions')))
      expect(names_in('ja').first.values).to all(match(/[^[:ascii:]]/))
    end

    it 'come in the language of the chat the app answers, where no session is given' do
      host.instance_variable_set(:@session, { parameters: { 'ui_language' => 'fr' } })
      french = described_class.interface_names['fr'].slice('Easy submit', 'Settings', 'Actions')
      expect(host.search_manual(query: 'submit')[:interface_names]).to eq(french)
      expect(host.read_manual_page(path: 'basic-usage/basic-apps.md')[:interface_names]).to eq(french)
    end

    it 'are left out where the interface is in English or its language is not known' do
      expect(names_in('en')).to eq([nil, nil])
      expect(names_in(nil)).to eq([nil, nil])
      expect(host.search_manual(query: 'submit', session: {})).not_to have_key(:interface_names)
    end

    it 'are left out where none is written' do
      result = host.read_manual_page(path: 'reference/configuration.md', session: { parameters: { 'ui_language' => 'ja' } })
      expect(result).to include(text: 'No names here.')
      expect(result).not_to have_key(:interface_names)
    end

    it 'are known in every other language of the interface, and are no names of apps' do
      expect(described_class.interface_names.keys).to match_array(%w[ja zh ko es fr de])
      expect(described_class.interface_names.values).to all(include('Easy submit', 'Settings'))
      expect(described_class.interface_names['ja']).not_to have_key('Chat')
    end
  end
end
