# frozen_string_literal: true

# Research Assistant's own tools: the research notes, and the code agents of
# the providers that have one. The apps are Chat of the same provider with
# these added (include_modules).

require_relative '../../lib/monadic/agents/openai_code_agent'
require_relative '../../lib/monadic/agents/grok_code_agent'
require_relative '../../lib/monadic/shared_tools/monadic_session_state'

# The research notes, kept in the session's state
module ResearchAssistantSessionState
  include Monadic::SharedTools::MonadicSessionState

  STATE_KEY = "research_assistant_context"
  # The lists of the state, each entry kept apart when the state is kept by
  # turn (what the research gathers): { field => the entry's field that names it }.
  LISTS = { "research_topics" => nil, "search_history" => nil, "findings" => nil, "sources" => nil, "notes" => nil }.freeze

  # Save research progress and context to session state. What each list is
  # given is added to what it holds: the notes of earlier questions stay.
  #
  # @param current_topic [String] The current research topic
  # @param research_topics [Array<String>] Research topics explored
  # @param search_history [Array<String>] Searches performed with brief results
  # @param findings [Array<String>] Key findings and insights
  # @param sources [Array<String>] Sources and citations
  # @param notes [Array<String>] Research notes and observations
  # @param session [Hash] Session object (automatically provided)
  # @return [String] JSON response with success status
  def save_research_progress(current_topic: nil, research_topics: nil,
                             search_history: nil, findings: nil, sources: nil, notes: nil, session: nil)
    existing = load_research_internal(session)

    given = { research_topics: research_topics, search_history: search_history, findings: findings,
              sources: sources, notes: notes }
    context = given.to_h { |field, entries| [field, Array(existing[field]) | Array(entries)] }
    context[:current_topic] = current_topic || existing[:current_topic]

    monadic_save_record(key: STATE_KEY, lists: LISTS, payload: context, session: session)
  end

  # Load research progress from session state.
  # Called by LLM to check current research state.
  #
  # @param session [Hash] Session object (automatically provided)
  # @return [String] JSON response with context data
  def load_research_progress(session: nil)
    default_context = {
      current_topic: nil,
      research_topics: [],
      search_history: [],
      findings: [],
      sources: [],
      notes: []
    }
    monadic_load_record(key: STATE_KEY, lists: LISTS, default: default_context, session: session)
  end

  # Add a finding to the research.
  #
  # @param finding [String] Key finding or insight
  # @param source [String] Source of the finding (optional)
  # @param session [Hash] Session object (automatically provided)
  # @return [String] JSON response with success status
  def add_finding(finding:, source: nil, session: nil)
    existing = load_research_internal(session)
    entry = source ? "#{finding} [Source: #{source}]" : finding
    all_findings = (existing[:findings] || []) + [entry]
    all_findings = all_findings.uniq

    # Also add source if provided
    all_sources = existing[:sources] || []
    all_sources = (all_sources + [source]).uniq if source

    context = existing.merge(findings: all_findings, sources: all_sources)
    monadic_save_record(key: STATE_KEY, lists: LISTS, payload: context, session: session)
  end

  # Add research topics explored.
  #
  # @param topics [Array<String>] Research topics to add
  # @param session [Hash] Session object (automatically provided)
  # @return [String] JSON response with success status
  def add_research_topics(topics:, session: nil)
    existing = load_research_internal(session)
    all_topics = (existing[:research_topics] || []) + (topics || [])
    all_topics = all_topics.uniq

    context = existing.merge(research_topics: all_topics)
    monadic_save_record(key: STATE_KEY, lists: LISTS, payload: context, session: session)
  end

  # Record a search performed.
  #
  # @param query [String] The search query
  # @param result_summary [String] Brief summary of results (optional)
  # @param session [Hash] Session object (automatically provided)
  # @return [String] JSON response with success status
  def add_search(query:, result_summary: nil, session: nil)
    existing = load_research_internal(session)
    entry = result_summary ? "#{query} → #{result_summary}" : query
    all_searches = (existing[:search_history] || []) + [entry]

    context = existing.merge(search_history: all_searches)
    monadic_save_record(key: STATE_KEY, lists: LISTS, payload: context, session: session)
  end

  # Add sources/citations.
  #
  # @param sources [Array<String>] Sources to add
  # @param session [Hash] Session object (automatically provided)
  # @return [String] JSON response with success status
  def add_sources(sources:, session: nil)
    existing = load_research_internal(session)
    all_sources = (existing[:sources] || []) + (sources || [])
    all_sources = all_sources.uniq

    context = existing.merge(sources: all_sources)
    monadic_save_record(key: STATE_KEY, lists: LISTS, payload: context, session: session)
  end

  # Add research notes.
  #
  # @param notes [Array<String>] Notes to add
  # @param session [Hash] Session object (automatically provided)
  # @return [String] JSON response with success status
  def add_research_notes(notes:, session: nil)
    existing = load_research_internal(session)
    all_notes = (existing[:notes] || []) + (notes || [])
    all_notes = all_notes.uniq

    context = existing.merge(notes: all_notes)
    monadic_save_record(key: STATE_KEY, lists: LISTS, payload: context, session: session)
  end

  private

  # What the model is given of the state with each request, as load_research_progress
  # returns it (Monadic::TurnState::ModelState).
  def state_for_model(session)
    { data: Monadic::TurnState::ModelState.from_tool(load_research_progress(session: session)), load_tool: "load_research_progress" }
  end

  # The research's notes on the work screen (Monadic::TurnState::Notes).
  def state_notes
    { desk: true, title: "Research notes", key: STATE_KEY, values: { "current_topic" => "Current topic" },
      lists: { "research_topics" => { label: "Topics" }, "findings" => { label: "Findings" },
               "sources" => { label: "Sources" }, "notes" => { label: "Notes" },
               "search_history" => { label: "Searches" } } }
  end

  # Internal helper to load research as Ruby hash (not JSON string)
  def load_research_internal(session)
    result = JSON.parse(monadic_load_record(key: STATE_KEY, lists: LISTS, default: {}, session: session))
    data = result["data"] || {}
    {
      current_topic: data["current_topic"],
      research_topics: data["research_topics"] || [],
      search_history: data["search_history"] || [],
      findings: data["findings"] || [],
      sources: data["sources"] || [],
      notes: data["notes"] || []
    }
  rescue StandardError
    {
      current_topic: nil,
      research_topics: [],
      search_history: [],
      findings: [],
      sources: [],
      notes: []
    }
  end
end

module ResearchAssistantOpenAITools
  include MonadicHelper
  include Monadic::Agents::OpenAICodeAgent

  def openai_code_agent(task:, research_context: nil, data_structure: nil)
    prompt = build_openai_code_prompt(task: task, context: research_context, current_code: data_structure)
    call_openai_code(prompt: prompt, app_name: "ResearchAssistant")
  end
end

module ResearchAssistantGrokTools
  include MonadicHelper
  include Monadic::Agents::GrokCodeAgent

  def grok_code_agent(task:, research_context: nil, data_structure: nil)
    prompt = build_grok_code_prompt(task: task, context: research_context, current_code: data_structure)
    call_grok_code(prompt: prompt, app_name: "ResearchAssistantGrok")
  end
end
