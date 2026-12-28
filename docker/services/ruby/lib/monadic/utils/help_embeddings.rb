# frozen_string_literal: true

require 'json'

require_relative '../vector_store'
require_relative '../embeddings'

# HelpEmbeddings provides retrieval over the Monadic Chat documentation corpus.
# Storage is delegated to Qdrant via Monadic::VectorStore; embedding inference
# is delegated to the embeddings_service via Monadic::Embeddings::Client.
#
# This class intentionally does not subclass anything: PDF retrieval uses a
# different concrete class (Monadic::PdfStore) so we can keep schemas, payload
# shapes, and tuning knobs decoupled.
class HelpEmbeddings
  Schema = Monadic::VectorStore::Schema

  COLLECTIONS = [Schema::HELP_DOCS, Schema::HELP_ITEMS].freeze

  def initialize(vector_store: Monadic::VectorStore.default_backend,
                 embeddings: Monadic::Embeddings.default_client)
    @store = vector_store
    @embeddings = embeddings
  end

  # Expose for the loader and for tests; callers should generally not poke
  # the underlying store directly.
  attr_reader :store, :embeddings

  # ─── Read API (used by the manual tools) ─
  # Without include_internal, an internal document or passage is left out
  # here as well as by the store's filter.

  # Passages looked at for each one returned, so that a page with many near
  # passages leaves room for others.
  CANDIDATES = 4

  def find_closest_text(text, top_n: 10, include_internal: false)
    vec = embed_query(text)
    filter = include_internal ? nil : without_internal_filter
    hits = @store.search(
      collection: Schema::HELP_ITEMS,
      vector: vec, vector_name: 'content',
      filter: filter, limit: top_n
    )
    pages = doc_payloads(hits.map { |hit| hit.dig('payload', 'doc_id') }, include_internal: include_internal)
    hits.filter_map { |hit| item_hit_to_row(hit, pages, include_internal: include_internal) }
  end

  # Group nearest items by document so a single document does not flood
  # the result list. Returns at most chunks_per_result chunks per doc.
  def find_closest_text_multi(text, chunks_per_result: 3, top_n: 5, include_internal: false)
    initial = find_closest_text(text,
                                top_n: top_n * chunks_per_result * CANDIDATES,
                                include_internal: include_internal)
    grouped = {}
    initial.each do |row|
      doc_id = row[:doc_id]
      grouped[doc_id] ||= []
      grouped[doc_id] << row if grouped[doc_id].length < chunks_per_result
    end
    grouped.values.take(top_n).flatten
  end

  def find_closest_doc(text, top_n: 5, language: nil, include_internal: false)
    vec = embed_query(text)
    filter = language ? language_filter(language) : nil
    hits = @store.search(
      collection: Schema::HELP_DOCS,
      vector: vec, vector_name: 'content',
      filter: visibility_filter(filter, include_internal: include_internal), limit: top_n
    )
    hits.map { |hit| doc_hit_to_row(hit) }
  end

  def list_titles(language: nil, include_internal: false)
    filter = language ? language_filter(language) : nil
    docs = scroll_all(Schema::HELP_DOCS, filter: filter, include_internal: include_internal)
    docs.filter_map do |point|
      payload = point['payload'] || {}
      next unless include_internal || payload['is_internal'] == false

      {
        doc_id: point['id'],
        title: payload['title'],
        file_path: payload['file_path'],
        section: payload['section'],
        language: payload['language']
      }
    end
  end

  def get_text_snippets(doc_id, include_internal: false)
    return [] unless fetch_doc_payload(doc_id, include_internal: include_internal)

    items = scroll_all(Schema::HELP_ITEMS, filter: doc_id_filter(doc_id),
                       include_internal: include_internal)
    items
      .map { |p| p['payload'] || {} }
      .select { |p| include_internal || p['is_internal'] == false }
      .sort_by { |p| (p['position'] || 0).to_i }
      .map do |p|
        {
          text: p['text'],
          position: p['position'],
          heading: p['heading'],
          metadata: p['metadata'] || {}
        }
      end
  end

  # MCP adapter compatibility: tightened formatting around find_closest_text_multi.
  def search(query:, num_results: 3, include_internal: false)
    rows = find_closest_text_multi(query, chunks_per_result: 1, top_n: num_results,
                                  include_internal: include_internal)
    rows.map do |r|
      {
        title: r[:title],
        content: r[:text],
        metadata: r[:metadata],
        distance: 1.0 - r[:similarity].to_f
      }
    end
  end

  def get_stats(include_internal: false)
    docs = scroll_all(Schema::HELP_DOCS, include_internal: include_internal)
    by_lang = Hash.new(0)
    docs.each do |p|
      by_lang[p.dig('payload', 'language') || 'unknown'] += 1
    end
    # Count visible children of visible parents, not the unfiltered item
    # count cached in each document's payload.
    doc_ids = docs.to_h { |doc| [doc['id'], true] }
    total_items = scroll_all(Schema::HELP_ITEMS, include_internal: include_internal)
                  .count { |item| doc_ids.key?(item.dig('payload', 'doc_id')) }
    avg = docs.empty? ? 0.0 : (total_items.to_f / docs.size).round(2)
    {
      documents_by_language: by_lang,
      total_items: total_items,
      avg_items_per_doc: avg
    }
  end

  def get_unique_categories(include_internal: false)
    scroll_all(Schema::HELP_DOCS, include_internal: include_internal)
      .map { |p| p.dig('payload', 'metadata', 'category') }
      .compact
      .uniq
      .sort
  end

  def get_by_category(category, include_internal: false)
    scroll_all(Schema::HELP_DOCS, filter: category_filter(category),
               include_internal: include_internal).map do |doc|
      payload = doc['payload'] || {}
      doc_id = doc['id']
      items = scroll_all(Schema::HELP_ITEMS, filter: doc_id_filter(doc_id),
                         include_internal: include_internal)
              .sort_by { |i| (i.dig('payload', 'position') || 0).to_i }
      content = items.map { |i| i.dig('payload', 'text') }.compact.join("\n\n")
      {
        doc_id: doc_id,
        title: payload['title'],
        file_path: payload['file_path'],
        section: payload['section'],
        language: payload['language'],
        metadata: payload['metadata'] || {},
        content: content
      }
    end
  end

  # ─── Build / bootstrap API ─────────────────────────────────────────

  # Insert or update a single document. Caller supplies a pre-computed
  # embedding (build pipelines compute them in batches before calling).
  def upsert_doc(doc)
    @store.upsert_points(
      collection: Schema::HELP_DOCS,
      points: [{
        id: doc.fetch(:id),
        vector: { 'content' => doc.fetch(:embedding) },
        payload: doc_payload(doc)
      }]
    )
  end

  def upsert_item(item)
    @store.upsert_points(
      collection: Schema::HELP_ITEMS,
      points: [{
        id: item.fetch(:id),
        vector: { 'content' => item.fetch(:embedding) },
        payload: item_payload(item)
      }]
    )
  end

  # Drop both collections and recreate them empty.
  def clear_all_help_data
    COLLECTIONS.each { |name| @store.delete_collection(name: name) }
    bootstrap_collections!
  end

  # Create collections if they do not yet exist. Idempotent.
  def bootstrap_collections!
    COLLECTIONS.each do |name|
      next if @store.collection_exists?(name: name)
      defn = Schema::DEFINITIONS[name]
      @store.create_collection(
        name: name,
        vectors: defn[:vectors],
        payload_indexes: defn[:payload_indexes]
      )
    end
  end

  def data_loaded?
    bootstrap_collections!
    @store.count(collection: Schema::HELP_DOCS) > 0
  end

  private

  def embed_query(text)
    @embeddings.embed_query(text)
  end

  def doc_payload(doc)
    {
      'title' => doc[:title],
      'file_path' => doc[:file_path],
      'section' => doc[:section],
      'language' => doc[:language] || 'en',
      'items' => doc[:items] || 0,
      'is_internal' => doc[:is_internal] || false,
      'metadata' => doc[:metadata] || {}
    }
  end

  def item_payload(item)
    {
      'doc_id' => item[:doc_id],
      'text' => item[:text],
      'position' => item[:position],
      'heading' => item[:heading],
      'language' => item[:language] || 'en',
      'is_internal' => item[:is_internal] || false,
      'metadata' => item[:metadata] || {}
    }
  end

  # pages: doc_payloads of the hits' documents.
  def item_hit_to_row(hit, pages, include_internal: false)
    payload = hit['payload'] || {}
    return nil unless include_internal || payload['is_internal'] == false

    doc_payload = pages[payload['doc_id']]
    return nil unless doc_payload

    {
      text: payload['text'],
      doc_id: payload['doc_id'],
      position: payload['position'],
      heading: payload['heading'],
      metadata: payload['metadata'] || {},
      title: doc_payload['title'],
      file_path: doc_payload['file_path'],
      section: doc_payload['section'],
      language: payload['language'],
      similarity: hit['score'].to_f
    }
  end

  def doc_hit_to_row(hit)
    payload = hit['payload'] || {}
    {
      doc_id: hit['id'],
      title: payload['title'],
      file_path: payload['file_path'],
      section: payload['section'],
      language: payload['language'],
      items: payload['items'].to_i,
      metadata: payload['metadata'] || {},
      similarity: hit['score'].to_f
    }
  end

  def fetch_doc_payload(doc_id, include_internal: false)
    doc_payloads([doc_id], include_internal: include_internal)[doc_id]
  end

  # The documents of doc_ids that may be shown, read at once: { id => payload }.
  def doc_payloads(doc_ids, include_internal: false)
    ids = doc_ids.compact.uniq
    return {} if ids.empty?

    @store.retrieve_points(collection: Schema::HELP_DOCS, ids: ids).each_with_object({}) do |point, found|
      payload = point['payload']
      found[point['id']] = payload if payload && (include_internal || payload['is_internal'] == false)
    end
  end

  # Keep every clause of the incoming filter (should / must_not as well as
  # must) and add the public-only condition to its must list.
  def visibility_filter(filter, include_internal: false)
    return filter if include_internal

    base = filter || {}
    base.merge(must: Array(base[:must]) + without_internal_filter[:must])
  end

  def without_internal_filter
    { must: [{ key: 'is_internal', match: { value: false } }] }
  end

  def language_filter(lang)
    { must: [{ key: 'language', match: { value: lang } }] }
  end

  def doc_id_filter(doc_id)
    { must: [{ key: 'doc_id', match: { value: doc_id.to_i } }] }
  end

  def category_filter(category)
    { must: [{ key: 'metadata.category', match: { value: category } }] }
  end

  def scroll_all(collection, filter: nil, batch_size: 256, include_internal: false)
    filter = visibility_filter(filter, include_internal: include_internal)
    results = []
    offset = nil
    loop do
      page = @store.scroll(
        collection: collection,
        filter: filter,
        limit: batch_size,
        offset: offset
      )
      results.concat(page[:points])
      break if page[:next].nil?
      offset = page[:next]
    end
    results
  end
end
