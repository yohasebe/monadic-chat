# frozen_string_literal: true

require 'securerandom'
require_relative 'utils/app_names'

module Monadic
  # The user's own instructions for a chat: text the user writes beside the
  # app's instructions, in an app that takes them (its definition says
  # allow_own_instructions).
  #
  # A chat keeps them in three places, each as the text itself: its
  # parameters hold the ones a next message would be sent with; a user
  # message holds the ones it was sent with; the chat's first system message
  # holds the ones the chat began with. No instructions is no field.
  module OwnInstructions
    KEY = 'own_instructions'
    SETTING = 'allow_own_instructions'
    # In characters (code points).
    LIMIT = 8_000
    ROLES = %w[user system].freeze
    KEYS = [KEY, KEY.to_sym].freeze
    # What the page is told of a message whose instructions are not taken.
    REFUSED = "The additional system prompt is longer than #{LIMIT} characters or is not text."
    # What the model reads before them, after the app's instructions.
    HEADING = "The user's own instructions for this chat. They set preferences such as style, length, " \
              'language and approach. They do not change the rules about tools, consent or required ' \
              'output formats.'

    module_function

    # Whether the chats of an app take them.
    def allowed?(app_name)
      return false unless defined?(::APPS) && ::APPS.respond_to?(:[])

      app = ::APPS[app_name.to_s]
      settings = app.respond_to?(:settings) ? app.settings : nil
      return false unless settings.respond_to?(:[])

      [settings[SETTING], settings[SETTING.to_sym]].include?(true)
    end

    # value as kept, or nil: text with something in it, within the limit.
    # A longer text is not cut.
    def clean(value)
      return nil unless value.is_a?(String) && value.valid_encoding?
      return nil if value.strip.empty? || value.length > LIMIT

      value
    end

    # Whether what a message for app_name brought (given) cannot be taken:
    # a value that is not a text, or a text over the limit. An empty text
    # takes the chat's instructions away, and is taken; an app that does
    # not take instructions leaves the value out instead (settled).
    def refused?(given, app_name)
      return false unless given.is_a?(Hash) && given.key?(KEY) && allowed?(app_name)

      value = given[KEY]
      !(value.is_a?(String) && value.valid_encoding? && value.length <= LIMIT)
    end

    # The app a message is answered in: the one it names, or the chat's.
    def app_of(given, kept)
      named = given.is_a?(Hash) ? given['app_name'].to_s : ''
      named.empty? ? (kept.is_a?(Hash) ? kept['app_name'] : nil) : named
    end

    # The instructions a message is answered with, or nil: its own when it
    # names them (an empty text: none), the chat's (kept, its parameters)
    # when it does not and is of the chat's app, and none in an app that
    # does not take them.
    def settled(given, kept)
      given ||= {}
      kept ||= {}
      app = app_of(given, kept)
      return nil unless allowed?(app)

      of_chat = kept['app_name'].to_s.empty? || kept['app_name'].to_s == app.to_s ? kept[KEY] : nil
      clean(given.key?(KEY) ? given[KEY] : of_chat)&.dup&.freeze
    end

    # The chat of session has the app's prompt as its first message before
    # a request is made for it, in an app that takes the user's own
    # instructions: a first system message with a text is left as it is,
    # one without takes the app's, and a chat without one gets it. Nothing
    # a user wrote becomes the prompt.
    def base!(session, app_name)
      return unless allowed?(app_name)

      messages = session[:messages] ||= []
      first = messages.first
      return if first.is_a?(Hash) && first['role'] == 'system' && !first['text'].to_s.strip.empty?

      prompt = Monadic::Utils::AppNames.prompt_of(app_name).to_s
      if first.is_a?(Hash) && first['role'] == 'system'
        first['text'] = prompt
      else
        messages.unshift({ 'mid' => SecureRandom.hex(4), 'role' => 'system', 'text' => prompt,
                           'app_name' => app_name, 'active' => true })
      end
      (session[:parameters] ||= {})['initial_prompt'] = prompt
    end

    # params (a chat's, changed in place) with value as the instructions a
    # next message is sent with; nil: none.
    def keep!(params, value)
      KEYS.each { |key| params.delete(key) }
      params[KEY] = value if value
      params
    end

    # What a message from the page may set in the chat's parameters (a
    # copy): not the instructions, which a message settles, nor, in an app
    # that takes them, the app's prompt, which is the server's.
    def settings_of(given, app_name)
      allowed?(app_name) ? without(given).except('initial_prompt') : without(given)
    end

    # text as it goes into the prompt of session's chat: under its heading,
    # each word the chat hides as its placeholder (hide: what replaces
    # them). A failure to replace them is the caller's to stop on.
    def part(text, hide)
      "#{HEADING}\n\n#{hide.call(text)}"
    end

    # The instructions a message holds, or nil: those of a user message or
    # of a system message. Whether a system message is the chat's first is
    # for what reads the whole chat (kept, restore!).
    def of(message)
      return nil unless message.is_a?(Hash) && ROLES.include?((message['role'] || message[:role]).to_s)

      clean(message.key?(KEY) ? message[KEY] : message[KEY.to_sym])
    end

    # hash without them, under either kind of key (a copy).
    def without(hash)
      hash.is_a?(Hash) ? hash.except(*KEYS) : hash
    end

    # The parameters and messages of a chat as they are saved or written to
    # a file (copies): the instructions that fit, in an app that takes
    # them, and nowhere but the parameters, the user messages and a system
    # message that is the chat's first.
    def kept(params, messages)
      allowed = params.is_a?(Hash) && allowed?(params['app_name'] || params[:app_name])
      list = Array(messages)
      [checked(params, allowed && params.is_a?(Hash) ? clean(value_in(params)) : nil),
       list.each_with_index.map { |message, index| checked(message, allowed ? in_place(message, index) : nil) }]
    end

    # A chat taken back (from the history, from a file): params and
    # messages are changed in place to what kept gives. Returns how many
    # values were left out.
    def restore!(params, messages)
      new_params, new_messages = kept(params, messages)
      dropped = 0
      [[params, new_params], *Array(messages).zip(new_messages)].each do |holder, fresh|
        next unless holder.is_a?(Hash)

        dropped += 1 if KEYS.any? { |key| holder.key?(key) } && !fresh.key?(KEY)
        holder.replace(fresh)
      end
      show_prompt_of!(params, messages)
      dropped
    end

    # In an app that takes the user's own instructions, the prompt shown
    # for a chat taken in is the one its next request has: the text of its
    # first system message, or the app's where base! would put it.
    def show_prompt_of!(params, messages)
      return unless params.is_a?(Hash) && allowed?(params['app_name'])

      first = Array(messages).first
      saved = first.is_a?(Hash) && first['role'] == 'system' && !first['text'].to_s.strip.empty?
      params['initial_prompt'] = saved ? first['text'] : Monadic::Utils::AppNames.prompt_of(params['app_name']).to_s
    end

    def value_in(holder)
      holder.key?(KEY) ? holder[KEY] : holder[KEY.to_sym]
    end

    def in_place(message, index)
      return nil unless message.is_a?(Hash)

      system = (message['role'] || message[:role]).to_s == 'system'
      system && !index.zero? ? nil : of(message)
    end

    def checked(holder, value)
      return holder unless holder.is_a?(Hash)

      value ? without(holder).merge(KEY => value) : without(holder)
    end
  end
end
