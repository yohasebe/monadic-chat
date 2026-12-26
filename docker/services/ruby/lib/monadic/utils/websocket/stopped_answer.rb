# frozen_string_literal: true

require_relative '../tts_instruction_extractor'
require_relative '../tts_marker_vocabulary'
require_relative '../privacy/words'
require_relative '../../workbench/unfinished'

# What is kept of an answer the user stopped (ReplyHandle#keep?): the text
# written by then and what its finished tools made, as a message marked
# "interrupted". What the tool stopped with it had begun is taken off.
module WebSocketHelper
  # The end of a placeholder of a hidden word, cut short.
  CUT_PLACEHOLDER = /<(?:<[A-Z_\d]*>?)?\z/

  # Called by the answer's worker, before it gives the end. answers: what it
  # made, when it had finished and was not taken yet; text: what was written
  # so far; hidden_with: the snapshot of the chat's words the text was
  # written with, or nil. Nothing is kept when nothing was written or made.
  private def keep_stopped_answer(connection, obj, session, handle, answers:, text:, hidden_with:, settings:)
    return if handle.chat_id != session[Monadic::Workspace::Chats::SESSION_KEY]

    request_id = handle.request_id
    saved_as(session, handle.tab) do
      answers = [answer_so_far(session, request_id, text, hidden_with)].compact if answers.nil? || answers.empty?
      answers.each do |answer|
        record_answer(connection, obj, session, answer, request_id: request_id, turn: settings, stopped: true)
      end
    end
  end

  # What was written and made by the stop, as a provider's helper returns an
  # answer; nil when there is nothing.
  private def answer_so_far(session, request_id, text, hidden_with)
    unfinished = Monadic::Workbench::Unfinished
    unfinished.take_off(request_id)
    text = stopped_text(session, text, hidden_with)
    text = unfinished.names_of_finished(request_id) if text.empty? && !session[:tool_html_fragments]&.any?
    return if text.nil?

    message = { "content" => text, "vocabulary_map" => vocabulary_map_of(session) }.compact
    { "choices" => [{ "message" => message }] }
  end

  # The text as it is kept: without a directive or a placeholder cut short,
  # the chat's words put back, and a code block left open closed. A text a
  # tool was given as the reply (tts_target) stands for one not written.
  private def stopped_text(session, text, hidden_with)
    extractor = Monadic::Utils::TtsInstructionExtractor
    text = text.to_s
    if Monadic::Utils::TtsMarkerVocabulary.instruction_capable?(get_session_params["tts_provider"])
      text = extractor.strip_cut_short(text)
    end
    text = extractor.extract(session[:tts_text]).first.to_s if text.strip.empty?
    text = hidden_with.restore(text.sub(CUT_PLACEHOLDER, '')) if hidden_with
    text = with_local_paths(text).strip
    text.scan(/^```/).size.odd? ? "#{text}\n```" : text
  end

  # The paths a model writes for files of its own sandbox, as paths here.
  private def with_local_paths(text)
    text.gsub(%r{\bsandbox:/([^\s"'<>]+)}, '/\1').gsub(%r{^/mnt/([^\s"'<>]+)}, '/\1')
  end

  # The app's tokens and the paths they stand for, for the page's card; nil
  # for an app without any.
  private def vocabulary_map_of(session)
    app_name = session.dig(:parameters, "app_name")
    app_settings = (defined?(APPS) && app_name) ? APPS[app_name]&.settings : nil
    require_relative '../../substitution/vocabulary'
    pipeline = session[:_substitution_pipeline] ||
               Monadic::Substitution::Vocabulary.build_pipeline(session, app_settings)
    map = pipeline&.vocabulary_map
    map unless map.nil? || map.empty?
  end
end
