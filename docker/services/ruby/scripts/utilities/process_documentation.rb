#!/usr/bin/env ruby
# frozen_string_literal: true

# Build-time help database generator. Reads docs/*.md (and optionally
# docs_dev/*.md when --include-internal is passed), chunks them, embeds
# each chunk via the embeddings_service container, and writes a JSON dump
# at docker/services/ruby/help_data/help_db.json.
#
# Runtime model: the Ruby image bakes in this dump. Monadic::Help::Installation
# loads it into Qdrant only when the user requests installation from the UI.
# Therefore this script does not need a running Qdrant container — only
# embeddings_service.

require 'fileutils'
require 'json'
require 'open3'
require 'set'
require 'digest'
require 'time'

require_relative '../../lib/monadic/utils/env_file'
require_relative '../../lib/monadic/utils/secret_references'

# The config env file through EnvFile, as the server reads it: a valid
# EMBEDDINGS_DEV_PORT is taken from it; EMBEDDINGS_URL is read from the shell.
# No key is needed here, so none stays in the environment.
config_path = File.expand_path('~/monadic/config/env')
Monadic::Utils::SecretReferences.scrub_env!(loaded: Monadic::Utils::EnvFile.load!(config_path)) if File.exist?(config_path)

require_relative '../../lib/monadic/embeddings'
require_relative '../../lib/monadic/vector_store/schema'

class ProcessDocumentation
  Schema = Monadic::VectorStore::Schema

  PROJECT_ROOT  = File.expand_path('../../../../..', __dir__)
  DOCS_PATH     = File.join(PROJECT_ROOT, 'docs')
  DOCS_DEV_PATH = File.join(PROJECT_ROOT, 'docs_dev')

  HELP_DATA_DIR  = File.expand_path('../../help_data', __dir__)
  DUMP_PATH      = File.join(HELP_DATA_DIR, 'help_db.json')

  # The embedding model reads 512 tokens; a longer passage is searched by its
  # beginning only.
  CHUNK_SIZE   = ENV.fetch('HELP_CHUNK_SIZE',   '1500').to_i
  OVERLAP_SIZE = ENV.fetch('HELP_OVERLAP_SIZE', '200').to_i
  # The releases of CHANGELOG.md the manual holds, newest first: what older
  # ones say may no longer be so.
  CHANGELOG_RELEASES = 1
  RELEASE = /\A- \[[A-Z][a-z]+, \d{4}\] \S/
  # Pages of docs/ the manual leaves out: changelog.md shows CHANGELOG.md.
  LEFT_OUT = %w[index.md changelog.md].freeze
  DUMP_VERSION = '1'
  EMBEDDING_MODEL_LABEL = 'intfloat/multilingual-e5-base'

  def initialize(embeddings: Monadic::Embeddings.default_client)
    raise 'HELP_OVERLAP_SIZE must be 0 or more and less than HELP_CHUNK_SIZE' unless (0...CHUNK_SIZE).cover?(OVERLAP_SIZE)

    @embeddings = embeddings
    @processed_files = 0
    @total_chunks = 0
    @docs_points = []
    @items_points = []
    @next_doc_id = 1
    @next_item_id = 1
  end

  # `public_only` is the shipping guarantee and wins over everything else.
  # Without it, DEBUG_MODE in the build environment silently pulls docs_dev/
  # into a dump that is then packaged, so the release build must pass it
  # rather than merely omitting --include-internal.
  def process_all_docs(include_internal: false, public_only: false)
    include_internal = false if public_only
    include_internal ||= (ENV['DEBUG_MODE'] == 'true') unless public_only

    puts 'Starting documentation processing...'
    puts "Docs path:           #{DOCS_PATH}"
    puts "Include internal:    #{include_internal}"
    puts "Embeddings endpoint: #{Monadic::Embeddings::Endpoint.base_url}"
    puts "Dump output:         #{DUMP_PATH}"

    info = @embeddings.info
    actual_dim = info['dimension']
    if actual_dim != Schema::EMBEDDING_DIMENSION
      raise "Embeddings service reports dimension #{actual_dim}; schema expects #{Schema::EMBEDDING_DIMENSION}"
    end

    process_root_docs
    process_language_docs('en', DOCS_PATH, is_internal: false)

    if include_internal
      puts "\n=== Processing Internal Documentation ==="
      if Dir.exist?(DOCS_DEV_PATH)
        process_language_docs('en', DOCS_DEV_PATH, is_internal: true)
      else
        puts "Warning: Internal docs path does not exist: #{DOCS_DEV_PATH}"
      end
    end

    write_dump

    puts "\n=== Processing Complete ==="
    puts "Files processed:  #{@processed_files}"
    puts "Total chunks:     #{@total_chunks}"
    puts "Docs collection:  #{@docs_points.size} points"
    puts "Items collection: #{@items_points.size} points"
    puts "Dump written to:  #{DUMP_PATH}"
  end

  private

  # ─── Document discovery ────────────────────────────────────────────────

  # Only documents git tracks may go into the dump: a file present on disk
  # but gitignored or untracked is never indexed or packaged.
  def tracked_files
    @tracked_files ||= begin
      out, status = Open3.capture2('git', '-C', PROJECT_ROOT, 'ls-files', '-z')
      raise 'git ls-files failed; refusing to build a dump whose provenance is unknown' unless status.success?

      out.split("\x00").reject(&:empty?).to_set
    end
  end

  def tracked?(absolute_path)
    tracked_files.include?(absolute_path.sub(PROJECT_ROOT + '/', ''))
  end

  # The changelog's newest releases. The root README is left out: docs/README.md
  # is the page of that path.
  def process_root_docs
    path = File.join(PROJECT_ROOT, 'CHANGELOG.md')
    raise 'CHANGELOG.md is missing' unless File.exist?(path) && tracked?(path)

    puts 'Processing root: CHANGELOG.md'
    process_changelog(path)
  end

  def process_language_docs(language, base_path, is_internal: false)
    base = base_path.sub("#{PROJECT_ROOT}/", '')
    pages = pages_of(tracked_files.filter_map { |f| f.delete_prefix("#{base}/") if f.start_with?("#{base}/") }, language)
    found = pages_of(Dir.glob('**/*.md', base: base_path), language)
    raise "no documentation under #{base}/" if pages.empty?
    raise "documentation files are missing: #{(pages - found).first(5).join(', ')}" unless (pages - found).empty?

    skipped = found - pages
    unless skipped.empty?
      puts "Skipping #{skipped.size} untracked file(s) under #{base}/:"
      skipped.first(10).each { |f| puts "  #{base}/#{f}" }
    end

    pages.sort.each { |page| process_markdown_file(File.join(base_path, page), page, language, is_internal: is_internal) }
  end

  # The pages of the manual among paths (from the documentation's folder):
  # no other language's, no part of another page (_name) and none LEFT_OUT.
  def pages_of(paths, language)
    paths.select do |path|
      folders = path.split('/')
      path.end_with?('.md') && !LEFT_OUT.include?(path) && folders.none? { |name| name.start_with?('_') } &&
        !folders.include?('node_modules') && (language != 'en' || !%w[ja zh ko].intersect?(folders))
    end
  end

  # ─── Per-file processing ───────────────────────────────────────────────

  def process_changelog(file_path)
    content = newest_releases(File.read(file_path, encoding: 'utf-8'))
    raise 'CHANGELOG.md has no release' if content.empty?

    items = passages_of([{ heading: 'CHANGELOG', content: content }]).map do |item|
      item.merge(is_internal: false, metadata: item[:metadata].merge(file_path: 'CHANGELOG.md', is_root_doc: true))
    end
    embed_and_store({ title: 'CHANGELOG', file_path: 'CHANGELOG.md', section: 'Overview', language: 'en',
                      items: items.length, is_internal: false,
                      metadata: { last_updated: File.mtime(file_path).to_s,
                                  content_hash: Digest::MD5.hexdigest(content), is_root_doc: true } }, items)
    @processed_files += 1
    @total_chunks += items.length
  end

  # A release is a list item of the first level that begins with its date.
  def newest_releases(content)
    content.split(/^(?=- )/).select { |part| part.match?(RELEASE) }.first(CHANGELOG_RELEASES).join
  end

  def process_markdown_file(file_path, relative_path, language, is_internal: false)
    puts "Processing: #{relative_path} (#{language})#{is_internal ? ' (internal)' : ''}"
    content = File.read(file_path, encoding: 'utf-8')

    sections = parse_markdown_sections(content)
    items = passages_of(sections).map do |item|
      item.merge(is_internal: is_internal, metadata: item[:metadata].merge(file_path: relative_path))
    end
    raise "#{relative_path} is empty" if items.empty?

    doc_data = {
      title: sections.find { |sec| sec[:level] == 1 }&.fetch(:heading) || extract_title_from_path(relative_path),
      file_path: relative_path,
      section: extract_section_from_path(relative_path),
      language: language,
      items: items.length,
      is_internal: is_internal,
      metadata: {
        last_updated: File.mtime(file_path).to_s,
        content_hash: Digest::MD5.hexdigest(content)
      }
    }
    embed_and_store(doc_data, items)
    @processed_files += 1
    @total_chunks += items.length
  end

  # ─── Embedding + dump-shape conversion ─────────────────────────────────

  def embed_and_store(doc_data, items)
    # What a passage is found by: the page and the headings it stands under,
    # then its text.
    title = doc_data[:title]
    item_texts = items.map do |item|
      place = item[:heading].to_s.split(' > ').first == title ? item[:heading] : [title, item[:heading]].compact.join(' > ')
      "#{place}\n#{item[:text]}"
    end
    puts "  Embedding #{item_texts.length} chunks..."
    item_vectors = @embeddings.embed_passages(item_texts)
    doc_vector = mean_vector(item_vectors)

    doc_id = @next_doc_id
    @next_doc_id += 1

    @docs_points << {
      'id' => doc_id,
      'vector' => { 'content' => doc_vector },
      'payload' => {
        'title' => doc_data[:title],
        'file_path' => doc_data[:file_path],
        'section' => doc_data[:section],
        'language' => doc_data[:language] || 'en',
        'items' => doc_data[:items] || 0,
        'is_internal' => doc_data[:is_internal] || false,
        'metadata' => doc_data[:metadata] || {}
      }
    }

    items.each_with_index do |item, idx|
      @items_points << {
        'id' => @next_item_id,
        'vector' => { 'content' => item_vectors[idx] },
        'payload' => {
          'doc_id' => doc_id,
          'text' => item[:text],
          'position' => item[:position],
          'heading' => item[:heading],
          'language' => doc_data[:language] || 'en',
          'is_internal' => item[:is_internal] || false,
          'metadata' => item[:metadata] || {}
        }
      }
      @next_item_id += 1
    end
  end

  def write_dump
    FileUtils.mkdir_p(HELP_DATA_DIR)

    dump = {
      'version' => DUMP_VERSION,
      'embedding_model' => EMBEDDING_MODEL_LABEL,
      'embedding_dimension' => Schema::EMBEDDING_DIMENSION,
      'exported_at' => Time.now.utc.iso8601,
      'includes_internal' => @docs_points.any? { |p| p.dig('payload', 'is_internal') },
      'collections' => {
        Schema::HELP_DOCS  => { 'points' => @docs_points },
        Schema::HELP_ITEMS => { 'points' => @items_points }
      }
    }

    File.write(DUMP_PATH, JSON.pretty_generate(dump))
  end

  # ─── Markdown helpers ──────────────────────────────────────────────────

  FENCE = /\A\s*(`{3,}|~{3,})(.*)/
  # The site's own mark for a heading's address (docsify).
  ANCHOR = /\s*:id=([\w-]+)\s*\z/

  # The sections of a page, each under its headings. A # line inside a code
  # block is not a heading. A heading with no text of its own opens the next
  # section's text (lines), so that no passage is a bare heading.
  def parse_markdown_sections(content)
    sections = []
    current = { heading: 'Overview', content: +'', lines: [] }
    stack = []
    fence = nil

    content.each_line do |line|
      if fence.nil? && line =~ /^(\#{1,6})\s+(.+)$/
        level = Regexp.last_match(1).length
        text = Regexp.last_match(2).strip
        bare = current[:content].strip.empty?
        sections << current unless bare
        anchor = text[ANCHOR, 1]
        text = text.sub(ANCHOR, '')
        stack = stack.reject { |heading| heading[:level] >= level }
        parent = stack.last&.fetch(:text)
        stack += [{ level: level, text: text }]
        current = { heading: text, full_heading: stack.map { |heading| heading[:text] }.join(' > '), level: level,
                    anchor: anchor, parent_heading: parent, content: +'',
                    lines: (bare ? current[:lines] : []) + ["#{'#' * level} #{text}"] }
        next
      end

      if (mark, rest = line.match(FENCE)&.captures)
        if fence.nil?
          fence = mark
        elsif mark.start_with?(fence) && rest.strip.empty?
          fence = nil
        end
      end
      current[:content] << line
    end

    sections << current unless current[:lines].empty? && current[:content].strip.empty?
    sections
  end

  # The passages of a page's sections. offset is where a passage begins in
  # the page as it is read (MonadicSharedTools::Manual.page_text), overlap
  # how many of its characters repeat the passage before; nil begins a
  # section.
  def passages_of(sections)
    items = []
    at = 0
    sections.each_with_index do |sec, sidx|
      text = [*sec[:lines], sec[:content].strip].reject(&:empty?).join("\n\n")
      at += SECTION_BREAK.length unless items.empty?
      create_chunks(text).each_with_index do |(chunk, overlap), cidx|
        items << { text: chunk, position: items.length, heading: sec[:full_heading] || sec[:heading],
                   metadata: { section_index: sidx, chunk_index: cidx, heading_level: sec[:level], anchor: sec[:anchor],
                               parent_heading: sec[:parent_heading], offset: at - overlap.to_i, overlap: overlap }.compact }
        at += chunk.length - overlap.to_i
      end
    end
    items
  end

  SECTION_BREAK = "\n\n"

  # text in parts of at most CHUNK_SIZE characters, each with the number of
  # its characters that repeat the end of the part before (nil for the
  # first; at most OVERLAP_SIZE, in whole pieces). A part ends at the end of
  # a line, so that lists, tables and code keep their form; a long line is
  # cut between words.
  def create_chunks(text)
    text = text.strip
    return [] if text.empty?
    return [[text, nil]] if text.length <= CHUNK_SIZE

    chunks = []
    current = []
    overlap = nil
    pieces_of(text).each do |piece|
      if current.sum(&:length) + piece.length > CHUNK_SIZE
        chunks << [current.join, overlap]
        current = tail_of(current, [OVERLAP_SIZE, CHUNK_SIZE - piece.length].min)
        overlap = current.sum(&:length)
      end
      current << piece
    end
    chunks << [current.join, overlap]
  end

  def pieces_of(text)
    width = OVERLAP_SIZE.clamp(CHUNK_SIZE / 15, CHUNK_SIZE)
    text.lines.flat_map do |line|
      line.length <= CHUNK_SIZE / 2 ? [line] : line.scan(/.{1,#{width - 1}}(?:\s|\z)|.{1,#{width}}/m)
    end
  end

  def tail_of(pieces, limit)
    size = 0
    pieces.reverse.take_while { |piece| (size += piece.length) <= limit }.reverse
  end

  def extract_title_from_path(relative_path)
    parts = relative_path.split('/')
    filename = parts.last.sub(/\.md$/, '')
    title_parts = []
    if parts.length > 1
      title_parts << parts[-2].split(/[-_]/).map(&:capitalize).join(' ')
    end
    title_parts << filename.split(/[-_]/).map(&:capitalize).join(' ')
    title_parts.join(' - ')
  end

  def extract_section_from_path(relative_path)
    parts = relative_path.split('/')
    return 'General' if parts.length == 1
    parts[0].split(/[-_]/).map(&:capitalize).join(' ')
  end

  def mean_vector(vectors)
    return [] if vectors.empty?
    size = vectors.first.size
    sum = Array.new(size, 0.0)
    vectors.each { |v| v.each_with_index { |x, i| sum[i] += x.to_f } }
    sum.map { |x| x / vectors.size.to_f }
  end
end

if __FILE__ == $0
  ProcessDocumentation.new.process_all_docs(
    include_internal: ARGV.include?('--include-internal'),
    public_only: ARGV.include?('--public-only')
  )
end
