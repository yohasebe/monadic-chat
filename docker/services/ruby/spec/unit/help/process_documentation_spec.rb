# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../scripts/utilities/process_documentation'
require_relative '../../../lib/monadic/shared_tools/manual'

# How the manual's pages are cut into the passages the AI searches and reads.
RSpec.describe ProcessDocumentation do
  let(:embeddings) { double('embeddings') }
  let(:builder) { described_class.new(embeddings: embeddings) }
  let(:size) { described_class::CHUNK_SIZE }
  let(:page) do
    <<~MD
      # Guide

      Opening.

      ## Setup :id=set-up

      - one
      - two

      ```bash
      # not a heading
      run it
      ```

      ## Tables

      | a | b |
      |---|---|
      | 1 | 2 |
    MD
  end

  def items_of(content)
    allow(embeddings).to receive(:embed_passages) { |texts| (@passages = texts).map { [0.5] } }
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'guide.md')
      File.write(path, content)
      builder.send(:process_markdown_file, path, 'basic-usage/guide.md', 'en')
    end
    builder.instance_variable_get(:@items_points).map { |point| point['payload'] }
  end

  describe 'the pages of a folder' do
    around { |example| Dir.mktmpdir { |dir| (@root = dir) && example.run } }

    before do
      stub_const("#{described_class}::PROJECT_ROOT", @root)
      allow(embeddings).to receive(:embed_passages) { |texts| texts.map { [0.5] } }
    end

    def build(tracked, on_disk = tracked)
      on_disk.each do |path|
        FileUtils.mkdir_p(File.dirname(File.join(@root, path)))
        File.write(File.join(@root, path), path.end_with?('empty.md') ? "\n" : '# Page')
      end
      allow(builder).to receive(:tracked_files).and_return(tracked.to_set)
      builder.send(:process_language_docs, 'en', File.join(@root, 'docs'))
      builder.instance_variable_get(:@docs_points).map { |point| point['payload']['file_path'] }
    end

    it 'are the tracked English ones, without the parts of other pages' do
      others = %w[docs/ja/a.md docs/_sidebar.md docs/index.md docs/changelog.md]
      expect(build(%w[docs/a.md docs/b/c.md] + others, %w[docs/a.md docs/b/c.md docs/draft.md])).to eq(%w[a.md b/c.md])
    end

    it 'must all be there, and hold something' do
      expect { build(%w[docs/a.md docs/b.md], %w[docs/a.md]) }.to raise_error(/missing: b\.md/)
      expect { build(%w[docs/empty.md]) }.to raise_error(/empty\.md is empty/)
      expect { build([]) }.to raise_error(/no documentation/)
    end
  end

  # As the tools read it: the index gives its metadata with string keys.
  def read_back(items)
    MonadicSharedTools::Manual.page_text(JSON.parse(items.to_json).map { |i| { text: i['text'], metadata: i['metadata'] } })
  end

  before { allow($stdout).to receive(:write) }

  it 'gives each passage its headings, without the address mark, which it keeps apart' do
    items = items_of(page)
    expect(items.map { |i| i['heading'] }).to eq(['Guide', 'Guide > Setup', 'Guide > Tables'])
    expect(items.map { |i| i['metadata'][:anchor] }).to eq([nil, 'set-up', nil])
    expect(items[1]['text']).to include('# not a heading')
  end

  it 'opens a section with the headings above it that have no text of their own' do
    items = items_of("# Guide\n\n## Setup\n\n### Steps :id=steps\n\nDo it.\n")
    expect(items.map { |i| i['text'] }).to eq(["# Guide\n\n## Setup\n\n### Steps\n\nDo it."])
    expect(items[0]).to include('heading' => 'Guide > Setup > Steps', 'metadata' => include(anchor: 'steps'))
  end

  it 'keeps apart headings of the same level where a level was skipped' do
    items = items_of("# FAQ\n\n##### One?\n\nYes.\n\n##### Two?\n\nNo.\n")
    expect(items.map { |i| i['heading'] }).to eq(['FAQ > One?', 'FAQ > Two?'])
  end

  it 'ends a code block only at a bare mark at least as long as the one that opened it' do
    items = items_of("# Guide\n\n````text\n```ruby\n# inside\n```\n# inside too\n````\n\n## After\n\nText.\n")
    expect(items.map { |i| i['heading'] }).to eq(['Guide', 'Guide > After'])
  end

  it 'searches a passage by its page, its headings and its text' do
    items_of(page)
    expect(@passages[1]).to start_with("Guide > Setup\n## Setup\n\n- one")
  end

  it 'reads a page back whole, with its headings, lists, tables and code' do
    long = page + (1..200).map { |n| "- item #{n} of a long list with some words\n" }.join
    items = items_of(long)
    expect(items.map { |i| i['text'].length }.max).to be <= size
    read = read_back(items)
    expect(read).to eq(long.sub(' :id=set-up', '').strip)
    items.each { |i| expect(read[i['metadata'][:offset], i['text'].length]).to eq(i['text']) }
  end

  it 'cuts a line longer than a passage between words' do
    line = (1..1000).map { |n| "word#{n}" }.join(' ')
    items = items_of("#{line} #{'x' * 4000}")
    expect(items.map { |i| i['text'].length }.max).to be <= size
    expect(read_back(items)).to eq("#{line} #{'x' * 4000}")
  end

  it 'cuts a long run of spaces within a line' do
    text = "a#{' ' * 4000}b"
    items = items_of(text)
    expect(items.map { |i| i['text'].length }.max).to be <= size
    expect(read_back(items)).to eq(text)
  end

  it 'takes only the newest release of the changelog' do
    log = "- [May, 2030] 2.0\n  - New\n    - a\n- [April, 2030] 1.0\n  - Old\n"
    expect(builder.send(:newest_releases, "- A note\n#{log}")).to eq("- [May, 2030] 2.0\n  - New\n    - a\n")
  end

  it 'stops when a page cannot be embedded, instead of leaving it out' do
    allow(embeddings).to receive(:embed_passages).and_raise('no answer')
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'guide.md')
      File.write(path, page)
      expect { builder.send(:process_markdown_file, path, 'guide.md', 'en') }.to raise_error('no answer')
    end
  end
end
