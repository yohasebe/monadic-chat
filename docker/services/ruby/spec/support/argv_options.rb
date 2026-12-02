# frozen_string_literal: true

# The words of a command run as an argv, with each --name=value argument
# split into its option and its value, so a spec can read the value an option
# was given (the receiving script's OptionParser reads both forms alike).
module ArgvOptions
  module_function

  def words(argv)
    argv.flat_map { |arg| arg.match?(/\A--[a-z][a-z-]*=/) ? arg.split("=", 2) : [arg] }
  end

  # The value of the option name (--name=value) in argv, or nil.
  def value(argv, name)
    argv.find { |arg| arg.start_with?("--#{name}=") }&.delete_prefix("--#{name}=")
  end
end
