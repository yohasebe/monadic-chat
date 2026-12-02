# frozen_string_literal: true

require 'json'

module Monadic
  module Utils
    # Free text a bundled script needs (a prompt, the text to speak) goes to
    # it on stdin as one JSON object, never as an argument: arguments are
    # seen by other processes and written to the command log. The caller
    # dumps the fields; the script, given FLAG, reads them.
    module StdinFields
      FLAG = '--text-from-stdin'

      class Invalid < StandardError; end

      module_function

      # The JSON a caller writes to the script's stdin. Fields that are nil
      # are left out; every other value is sent as a string.
      def dump(fields)
        JSON.generate(fields.compact.to_h { |name, value| [name.to_s, value.to_s] })
      end

      # The named fields read from io (string keys); a field that is absent
      # is not in the result. Raises Invalid when io does not hold a JSON
      # object or a field is not a string.
      def read(io, names)
        data = JSON.parse(io.read.to_s)
        raise Invalid, 'stdin does not hold a JSON object' unless data.is_a?(Hash)

        names.map(&:to_s).each_with_object({}) do |name, fields|
          next unless data.key?(name)
          raise Invalid, "#{name} on stdin is not text" unless data[name].is_a?(String)

          fields[name] = data[name]
        end
      rescue JSON::ParserError
        raise Invalid, 'stdin does not hold a JSON object'
      end
    end
  end
end
