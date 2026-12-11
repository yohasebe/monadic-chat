# frozen_string_literal: true

# The text of an app's definition for specs that read MDSL files as text: an
# app based on another (`based_on`) is that app's definition followed by its
# own, as the definition is evaluated.
module MdslSource
  APPS_DIR = File.expand_path('../../apps', __dir__)

  module_function

  def read(file)
    own = File.read(file)
    base = own[/^\s*based_on\s+["'](\w+)["']/, 1]
    return own unless base

    base_file = Dir.glob(File.join(APPS_DIR, '*', '*.mdsl')).find { |path| File.read(path).match?(/^app\s+["']#{base}["']/) }
    raise "#{File.basename(file)}: no app '#{base}' to be based on" unless base_file

    "#{read(base_file)}\n#{own}"
  end
end
