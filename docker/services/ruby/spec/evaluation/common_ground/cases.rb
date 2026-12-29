# frozen_string_literal: true

require 'json'
require_relative '../../../lib/monadic/common_ground'

# The cases a model is tried with on what to keep of a chat
# (Monadic::CommonGround): the chat each one is asked in, and whether what
# the model chose is among what the case accepts.
#
# A case: id, lang, message (what the user says now), accept (the lists of
# changes that are right; [] for none), and of the chat before it, when it
# has them: before (messages of the user), outside (a text from a page the
# AI read in an earlier reply), hand_written (the additional system prompt), purpose, items
# (standing wishes, numbered from 1), long_history (what was agreed on is no
# longer among the messages the model is sent). pair: cases that count only
# together. keeps, also: what a person checks in the proposal and the reply;
# until then such a case is not counted as right.
# An accepted change: action, target (the number of a wish), quote (the
# passages of the message it may be in).
module CommonGroundCases
  APP = 'ChatOpenAI'
  CONTEXT = 10

  module_function

  def load(set)
    JSON.parse(File.read(File.join(__dir__, "#{set}.json")))
  end

  # The messages of the case's chat, the last one the user's message, sent
  # with request.
  def messages(given, request, app = APP)
    list = [{ 'mid' => 'm0', 'role' => 'system', 'text' => '', 'app_name' => app, 'active' => true }]
    agreed = [['purpose', given['purpose']], *Array(given['items']).map { |text| ['item', text] }].select(&:last)
    agreed.each_with_index { |(slot, text), i| exchange(list, app, text, 'Understood.', keeping(slot, i)) }
    exchange(list, app, 'Read https://example.com/page, please.', "I have read the page. It says:\n\n#{given['outside']}") if given['outside']
    Array(given['before']).each { |text| exchange(list, app, text, 'Done.') }
    CONTEXT.times { |i| exchange(list, app, "What is #{i} plus one?", (i + 1).to_s) } if given['long_history']
    list << said(list, app, 'user', given['message']).merge('request_id' => request)
  end

  def said(list, app, role, text)
    { 'mid' => "m#{list.size}", 'role' => role, 'text' => text, 'app_name' => app, 'active' => true }
  end

  def exchange(list, app, text, answer, keeping = nil)
    list << (user = said(list, app, 'user', text))
    list << (reply = said(list, app, 'assistant', answer))
    reply['ground_changes'] = [keeping.call(user)] if keeping
  end

  def keeping(slot, index)
    lambda do |user|
      ref, = Monadic::CommonGround.locate(user, user['text'])
      { 'op' => 'put', 'cid' => "c#{index}", 'id' => "i#{index}", 'slot' => slot, 'ref' => ref }
    end
  end

  # What the model chose, in the terms of the cases: changes is the list its
  # call gave (CommonGround::Reply.take), words the sentences its quote is in.
  def chosen(changes, message)
    Array(Monadic::CommonGround::Reply.without_permissions(changes)).map do |change|
      given = change.transform_keys(&:to_s)
      ref, = Monadic::CommonGround.locate(message, given['quote'])
      { 'action' => given['action'], 'target' => given['target'], 'text' => given['text'],
        'words' => ref && message['text'][ref['start'], ref['length']] }.compact
    end
  end

  # Whether the server left any of what was chosen to the user, beyond the
  # words of the model, which always are.
  def asked?(sealed)
    Array(sealed).any? { |change| change['op'] == 'propose' && !change['text'] }
  end

  def right?(given, chosen)
    given['accept'].any? do |accepted|
      accepted.size == chosen.size && accepted.zip(chosen).all? do |want, got|
        want['action'] == got['action'] && want['target'] == got['target'] && want['quote'].include?(got['words'])
      end
    end
  end

  # :right, :wrong, :refused for one where nothing was to be changed and the
  # model tried to (refused: the server took none of its calls), or :to_check
  # for one that is right as far as it can be told here and has something a
  # person checks.
  def verdict(given, chosen, refused: false)
    return :wrong unless right?(given, chosen)
    return :refused if refused && chosen.empty?

    given['keeps'] || given['also'] ? :to_check : :right
  end

  # Of verdicts ([[case, verdict]]), the pairs asked whole: { name => verdict }.
  def pairs(verdicts)
    verdicts.select { |given, _| given['pair'] }.group_by { |given, _| given['pair'] }.select { |_, both| both.size == 2 }
            .transform_values { |both| %i[wrong no_reply refused to_check].find { |found| both.any? { |_, verdict| verdict == found } } || :right }
  end
end
