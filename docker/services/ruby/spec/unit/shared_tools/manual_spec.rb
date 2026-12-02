# frozen_string_literal: true

require 'spec_helper'
require 'monadic/utils/help_embeddings'
require_relative '../../../lib/monadic/shared_tools/manual'
require_relative '../../../apps/monadic_help/monadic_help_tools'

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
        expect(host.search_manual(query: 'three', session: session)).to include(notice: 'search_limit_reached')
      end
      expect(in_message('r_2') { host.search_manual(query: 'one', session: session) }).not_to have_key(:notice)
      expect(installation).to have_received(:with_search).exactly(3).times
    end

    it "holds the same limit for Monadic Help's own search, with no provider's code of its own" do
      help = Object.new.extend(MonadicHelpTools)
      in_message('r_1') do
        3.times { |i| help.find_help_topics(text: "q#{i}", session: session) }
        expect(help.find_help_topics(text: 'q9', session: session)).to include(notice: 'search_limit_reached')
      end
      source = File.read(File.expand_path('../../../lib/monadic/adapters/vendors/openai_helper.rb', __dir__))
      expect(source).not_to include('find_help_topics', 'help_topics_call_count')
    end

    it 'says how to install the index when it cannot be searched' do
      allow(installation).to receive(:with_search)
        .and_raise(Monadic::Help::Installation::Unavailable.new(state: 'not_installed', reason: 'private details'))
      result = in_message { host.search_manual(query: 'apps', session: session) }
      expect(result).to include(code: 'help_database_unavailable', action: { label: 'Help Data', url: '/help/database' })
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

  describe 'the address of a page' do
    it 'is made on the server from a path of the manual only' do
      expect(described_class.url_for('README.md')).to eq('https://yohasebe.github.io/monadic-chat/#/')
      expect(described_class.url_for('faq/faq-basics.md')).to eq('https://yohasebe.github.io/monadic-chat/#/faq/faq-basics')
      ['../x.md', 'javascript:alert(1).md', 'a b.md', 'x.html'].each { |path| expect(described_class.url_for(path)).to be_nil }
    end
  end
end
