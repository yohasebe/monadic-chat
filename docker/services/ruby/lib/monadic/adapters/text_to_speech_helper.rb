require 'securerandom'
require_relative '../utils/stdin_fields'

module MonadicHelper
  def list_providers_and_voices
    send_command(command: ["tts_query.rb", "--list"], container: "ruby")
  end

  # Speaks text into an audio file of the shared folder, put in out_dir (a
  # run folder of a chat, or of the MCP server). Without one nothing is made.
  def text_to_speech(provider: "openai", text: "", speed: 1.0, voice_id: "alloy", language: "auto", instructions: "", out_dir: nil)
    return "Error occurred: there is no chat folder to keep the speech in." unless out_dir

    if CONFIG["TTS_DICT"] && !CONFIG["TTS_DICT"].empty?
      # Sort keys by length in descending order to process longer patterns first
      sorted_keys = CONFIG["TTS_DICT"].keys.sort_by { |k| -k.length }
      
      # Process each key individually to handle special characters like newlines
      sorted_keys.each do |key|
        # Use Regexp.escape to properly handle special characters in the key
        escaped_key = Regexp.escape(key)
        # Apply substitution for each key with multiline flag
        text = text.gsub(/#{escaped_key}/m) { CONFIG["TTS_DICT"][key] }
      end
    end

    # Unique per call: Time.now.to_i has 1-second resolution, so concurrent
    # syntheses (e.g. parallel Conduit jobs) would otherwise collide on the
    # same output filename. The random suffix prevents that.
    name = "#{Time.now.to_i}_#{SecureRandom.hex(4)}"

    # Every value can come from a model's tool call. The text and the
    # instructions go on stdin; each setting is one --name=value argument
    # (never read as another option); none of it is logged.
    command = [
      "tts_query.rb",
      Monadic::Utils::StdinFields::FLAG,
      "--out-dir=#{out_dir}",
      "--name=#{name}",
      "--provider=#{provider}",
      "--speed=#{speed}",
      "--voice=#{voice_id}",
      "--language=#{language}"
    ]
    send_command(command: command, container: "ruby", log: false,
                 stdin: Monadic::Utils::StdinFields.dump(text: text, instructions: instructions))
  end
end
