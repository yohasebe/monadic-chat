# frozen_string_literal: true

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
      dropped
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
