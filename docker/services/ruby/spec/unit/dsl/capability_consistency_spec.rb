# frozen_string_literal: true

require 'spec_helper'
require_relative '../../support/mdsl_source'
require_relative '../../../lib/monadic/dsl'
require_relative '../../../lib/monadic/dsl/loader'

# Every MDSL in apps/ is
# walked at suite startup and its resolved capability flags are pinned
# against an explicit, hand-maintained allocation.
#
# Two complementary contracts are enforced:
#
#   1. Per-MDSL invariants (always-on guards on the DSL itself).
#      - library_search=true  ⇒ library_save=true
#      These mirror finalize_capabilities! invariants in lib/monadic/dsl.rb;
#      this spec is the second line of defense if invariants ever weaken.
#
#   2. Group allocation pins (coverage check).
#      Every MDSL must appear in exactly one of three lists below
#      (KB-search / KB-save-only / Neither). Adding a new MDSL
#      → spec fails with "uncategorized MDSL: …", forcing the developer
#      to think about its capability profile and add it to the correct
#      list. Renaming or moving an MDSL similarly fails until the spec
#      is updated, keeping the docs/basic-usage/basic-apps.md table in
#      lockstep with the code.
#
# Production load order is mirrored at suite startup: all .rb companion
# files (constants/tools) are pre-required before MDSL evaluation, so
# an app's constants (such as its SYSTEM_PROMPT) are visible during
# the DSL eval (matching how lib/monadic.rb#load_app_files orders things).

APPS_DIR = File.expand_path('../../../apps', __dir__)

# Pre-require companion .rb files so MDSL eval has the symbols it needs.
# Best-effort — a few app-specific files may have test-env-only deps;
# any resulting MDSL load failure surfaces in the load_errors spec below.
Dir["#{APPS_DIR}/**/*.rb"].sort.each do |f|
  begin
    require f
  rescue Exception
    # silently skip — load_errors spec will surface MDSL-level failures
  end
end

# An app based on another comes after it: alone, it waits for it.
ALL_MDSL_FILES = Dir["#{APPS_DIR}/**/*.mdsl"].sort_by { |path| [MdslSource.base_file(path) ? 1 : 0, path] }.freeze

# Hand-maintained allocation of every MDSL into one of three capability
# groups. Sizes are sanity-pinned (the counts in the shared examples are
# the SSOT — the spec tells you which list is wrong when a new MDSL is
# added without registering it here).
KB_SEARCH_MDSLS = %w[
  auto_forge/auto_forge_claude.mdsl
  auto_forge/auto_forge_deepseek.mdsl
  auto_forge/auto_forge_gemini.mdsl
  auto_forge/auto_forge_grok.mdsl
  auto_forge/auto_forge_meta.mdsl
  auto_forge/auto_forge_mistral.mdsl
  auto_forge/auto_forge_ollama.mdsl
  auto_forge/auto_forge_openai.mdsl
  chat/chat_claude.mdsl
  chat/chat_cohere.mdsl
  chat/chat_deepseek.mdsl
  chat/chat_gemini.mdsl
  chat/chat_grok.mdsl
  chat/chat_meta.mdsl
  chat/chat_mistral.mdsl
  chat/chat_ollama.mdsl
  chat/chat_openai.mdsl
  code_interpreter/code_interpreter_claude.mdsl
  code_interpreter/code_interpreter_cohere.mdsl
  code_interpreter/code_interpreter_deepseek.mdsl
  code_interpreter/code_interpreter_gemini.mdsl
  code_interpreter/code_interpreter_grok.mdsl
  code_interpreter/code_interpreter_meta.mdsl
  code_interpreter/code_interpreter_mistral.mdsl
  code_interpreter/code_interpreter_openai.mdsl
  coding_assistant/coding_assistant_claude.mdsl
  coding_assistant/coding_assistant_cohere.mdsl
  coding_assistant/coding_assistant_deepseek.mdsl
  coding_assistant/coding_assistant_gemini.mdsl
  coding_assistant/coding_assistant_grok.mdsl
  coding_assistant/coding_assistant_meta.mdsl
  coding_assistant/coding_assistant_mistral.mdsl
  coding_assistant/coding_assistant_ollama.mdsl
  coding_assistant/coding_assistant_openai.mdsl
  concept_visualizer/concept_visualizer_claude.mdsl
  concept_visualizer/concept_visualizer_openai.mdsl
  document_generator/document_generator_claude.mdsl
  drawio_grapher/drawio_grapher_claude.mdsl
  drawio_grapher/drawio_grapher_gemini.mdsl
  drawio_grapher/drawio_grapher_grok.mdsl
  drawio_grapher/drawio_grapher_meta.mdsl
  drawio_grapher/drawio_grapher_openai.mdsl
  image_generator/image_generator_gemini.mdsl
  image_generator/image_generator_grok.mdsl
  image_generator/image_generator_openai.mdsl
  jupyter_notebook/jupyter_notebook_claude.mdsl
  jupyter_notebook/jupyter_notebook_gemini.mdsl
  jupyter_notebook/jupyter_notebook_grok.mdsl
  jupyter_notebook/jupyter_notebook_meta.mdsl
  jupyter_notebook/jupyter_notebook_openai.mdsl
  mail_composer/mail_composer_claude.mdsl
  mail_composer/mail_composer_cohere.mdsl
  mail_composer/mail_composer_deepseek.mdsl
  mail_composer/mail_composer_gemini.mdsl
  mail_composer/mail_composer_grok.mdsl
  mail_composer/mail_composer_meta.mdsl
  mail_composer/mail_composer_mistral.mdsl
  mail_composer/mail_composer_ollama.mdsl
  mail_composer/mail_composer_openai.mdsl
  math_tutor/math_tutor_claude.mdsl
  math_tutor/math_tutor_cohere.mdsl
  math_tutor/math_tutor_deepseek.mdsl
  math_tutor/math_tutor_gemini.mdsl
  math_tutor/math_tutor_grok.mdsl
  math_tutor/math_tutor_meta.mdsl
  math_tutor/math_tutor_mistral.mdsl
  math_tutor/math_tutor_openai.mdsl
  mermaid_grapher/mermaid_grapher_claude.mdsl
  mermaid_grapher/mermaid_grapher_gemini.mdsl
  mermaid_grapher/mermaid_grapher_grok.mdsl
  mermaid_grapher/mermaid_grapher_meta.mdsl
  mermaid_grapher/mermaid_grapher_openai.mdsl
  music_analyst/music_analyst_gemini.mdsl
  music_generator/music_generator_gemini.mdsl
  music_lab/music_lab_claude.mdsl
  music_lab/music_lab_gemini.mdsl
  music_lab/music_lab_grok.mdsl
  music_lab/music_lab_meta.mdsl
  music_lab/music_lab_openai.mdsl
  novel_writer/novel_writer_claude.mdsl
  novel_writer/novel_writer_cohere.mdsl
  novel_writer/novel_writer_deepseek.mdsl
  novel_writer/novel_writer_gemini.mdsl
  novel_writer/novel_writer_grok.mdsl
  novel_writer/novel_writer_meta.mdsl
  novel_writer/novel_writer_mistral.mdsl
  novel_writer/novel_writer_ollama.mdsl
  novel_writer/novel_writer_openai.mdsl
  research_assistant/research_assistant_claude.mdsl
  research_assistant/research_assistant_cohere.mdsl
  research_assistant/research_assistant_deepseek.mdsl
  research_assistant/research_assistant_gemini.mdsl
  research_assistant/research_assistant_grok.mdsl
  research_assistant/research_assistant_meta.mdsl
  research_assistant/research_assistant_mistral.mdsl
  research_assistant/research_assistant_openai.mdsl
  speech_draft_helper/speech_draft_helper_openai.mdsl
  syntax_tree/syntax_tree_claude.mdsl
  syntax_tree/syntax_tree_openai.mdsl
  translate/translate_claude.mdsl
  translate/translate_cohere.mdsl
  translate/translate_deepseek.mdsl
  translate/translate_gemini.mdsl
  translate/translate_grok.mdsl
  translate/translate_meta.mdsl
  translate/translate_mistral.mdsl
  translate/translate_ollama.mdsl
  translate/translate_openai.mdsl
  video_generator/video_generator_gemini.mdsl
  video_generator/video_generator_grok.mdsl
  voice_chat/voice_chat_claude.mdsl
  voice_chat/voice_chat_cohere.mdsl
  voice_chat/voice_chat_deepseek.mdsl
  voice_chat/voice_chat_gemini.mdsl
  voice_chat/voice_chat_grok.mdsl
  voice_chat/voice_chat_meta.mdsl
  voice_chat/voice_chat_mistral.mdsl
  voice_chat/voice_chat_ollama.mdsl
  voice_chat/voice_chat_openai.mdsl
].freeze

KB_SAVE_ONLY_MDSLS = %w[
  live_conversation/live_conversation_gemini.mdsl
  live_conversation/live_conversation_grok.mdsl
  live_conversation/live_conversation_meta.mdsl
  live_conversation/live_conversation_openai.mdsl
  live_practice/live_practice_gemini.mdsl
  live_practice/live_practice_grok.mdsl
  live_practice/live_practice_meta.mdsl
  live_practice/live_practice_openai.mdsl
  voice_interpreter/voice_interpreter_claude.mdsl
  voice_interpreter/voice_interpreter_cohere.mdsl
  voice_interpreter/voice_interpreter_deepseek.mdsl
  voice_interpreter/voice_interpreter_gemini.mdsl
  voice_interpreter/voice_interpreter_grok.mdsl
  voice_interpreter/voice_interpreter_meta.mdsl
  voice_interpreter/voice_interpreter_mistral.mdsl
  voice_interpreter/voice_interpreter_ollama.mdsl
  voice_interpreter/voice_interpreter_openai.mdsl
].freeze

NEITHER_MDSLS = %w[].freeze

ALL_EXPECTED_MDSLS = (
  KB_SEARCH_MDSLS + KB_SAVE_ONLY_MDSLS + NEITHER_MDSLS
).freeze

RSpec.describe 'MonadicDSL capability consistency (Phase 5)' do
  before(:all) do
    @states = {}
    @load_errors = {}
    ALL_MDSL_FILES.each do |path|
      begin
        state = MonadicDSL::Loader.load(path)
        if state.respond_to?(:settings)
          @states[path] = state.settings
        else
          @load_errors[path] = 'no settings on returned object'
        end
      rescue Exception => e
        @load_errors[path] = "#{e.class}: #{e.message[0, 120]}"
      end
    end
  end

  describe 'load coverage' do
    it 'every MDSL in apps/ loads cleanly (constants/tools pre-required)' do
      next_steps = @load_errors.map { |path, err| "  #{path.sub("#{APPS_DIR}/", '')} — #{err}" }.join("\n")
      expect(@load_errors).to be_empty,
                              "Some MDSLs failed to load. The capability spec cannot validate them; fix the load error first.\n#{next_steps}"
    end
  end

  describe 'allocation list coverage' do
    it 'every MDSL on disk is allocated to exactly one expected group' do
      on_disk = ALL_MDSL_FILES.map { |p| p.sub("#{APPS_DIR}/", '') }.sort
      expected = ALL_EXPECTED_MDSLS.sort
      uncategorized = on_disk - expected
      stale = expected - on_disk
      duplicates = ALL_EXPECTED_MDSLS.tally.select { |_, n| n > 1 }.keys

      expect(uncategorized).to be_empty,
                               "New MDSL(s) found on disk but not in any expected group list. " \
                               "Add them to KB_SEARCH_MDSLS / KB_SAVE_ONLY_MDSLS / NEITHER_MDSLS:\n#{uncategorized.map { |s| "  #{s}" }.join("\n")}"
      expect(stale).to be_empty,
                       "Expected MDSL(s) no longer present on disk. Remove them from the list:\n#{stale.map { |s| "  #{s}" }.join("\n")}"
      expect(duplicates).to be_empty,
                            "MDSL(s) appear in more than one expected group:\n#{duplicates.map { |s| "  #{s}" }.join("\n")}"
    end
  end

  describe 'per-MDSL invariants (mirror finalize_capabilities!)' do
    ALL_MDSL_FILES.each do |path|
      rel = path.sub("#{APPS_DIR}/", '')

      it "#{rel}: library_search=true ⇒ library_save=true" do
        s = @states[path]
        skip "load error: #{@load_errors[path]}" if s.nil?
        next unless s[:library_search] == true
        expect(s[:library_save]).to eq(true),
                                    "#{rel}: search-without-save is meaningless; library_save is #{s[:library_save].inspect}"
      end
    end
  end

  describe 'group allocation matches resolved capability flags' do
    # Each group implies a specific (library_save, library_search) pair.
    # This per-group sweep catches "wrong list" mistakes — e.g., adding an
    # artifact app to KB_SEARCH_MDSLS by mistake would surface here as a
    # mismatch.
    expected_triples = {
      kb_search:    { library_save: true,  library_search: true,  list: KB_SEARCH_MDSLS },
      kb_save_only: { library_save: true,  library_search: false, list: KB_SAVE_ONLY_MDSLS },
      neither:      { library_save: false, library_search: false, list: NEITHER_MDSLS }
    }

    expected_triples.each do |group, expected|
      describe "group: #{group}" do
        expected[:list].each do |rel|
          it "#{rel}: matches the #{group} pair (save=#{expected[:library_save]}, search=#{expected[:library_search]})" do
            path = File.join(APPS_DIR, rel)
            s = @states[path]
            skip "load error: #{@load_errors[path]}" if s.nil?

            expect(s[:library_save]).to eq(expected[:library_save])
            expect(s[:library_search]).to eq(expected[:library_search])
          end
        end
      end
    end
  end

  describe 'group sizes (sanity counters)' do
    # Pinned counts drift only when groups change, which is exactly the
    # situation we want to surface in code review. Update these when
    # consciously moving an app between groups.
    {
      'KB search'    => [KB_SEARCH_MDSLS, 119],
      'KB save only' => [KB_SAVE_ONLY_MDSLS, 17],
      'Neither'      => [NEITHER_MDSLS, 0]
    }.each do |label, (list, expected_size)|
      it "#{label}: list size is #{expected_size}" do
        expect(list.size).to eq(expected_size),
                             "#{label} list has #{list.size} entries; expected #{expected_size}. " \
                             'If the change is intentional, update the count here too.'
      end
    end

    it 'allocation totals match all *.mdsl on disk' do
      expect(ALL_EXPECTED_MDSLS.size).to eq(ALL_MDSL_FILES.size)
    end
  end
end
