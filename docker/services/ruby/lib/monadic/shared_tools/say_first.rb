# frozen_string_literal: true

require "json"

module MonadicSharedTools
  # The tools that take a while (TOOLS): the call itself carries one
  # sentence for the user, `say`, which the reply shows, and reads aloud,
  # before the tool runs (ToolRun, WebSocketHelper::ReplySpeech). The tool
  # is not given it.
  module SayFirst
    TOOLS = %w[create_image edit_image create_video create_music generate_application add_project_file].freeze

    PARAMETER = {
      name: :say, type: "string", required: true,
      description: "One short sentence to the user, in the language of the conversation, saying what you are about " \
                   "to make. It is shown, and read aloud, before the work begins: do not write it in the reply as well."
    }.freeze

    # The arguments of a call as far as they have come, up to the end of the
    # sentence they begin with.
    BEGINNING = /\A\s*\{\s*"say"\s*:\s*("(?:[^"\\]|\\.)*")/m

    # The sentence of a call of name whose arguments (JSON) are still coming,
    # or nil while it is not whole, or when they do not begin with it.
    def self.beginning(name, so_far)
      return unless TOOLS.include?(name.to_s) && (sentence = so_far.to_s[BEGINNING, 1])

      JSON.parse(sentence).strip
    rescue JSON::ParserError
      nil
    end

    # [the sentence, the arguments without it] for a call of name; the
    # sentence is nil for a tool that has none.
    def self.split(name, arguments)
      return [nil, arguments] unless TOOLS.include?(name.to_s) && arguments.respond_to?(:except)

      [(arguments[:say] || arguments["say"]).to_s.strip, arguments.except(:say, "say")]
    end
  end
end
