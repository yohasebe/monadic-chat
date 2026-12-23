# frozen_string_literal: true

# The text of an app's definition for specs that read MDSL files as text: an
# app based on another (`based_on`) is that app's definition followed by its
# own, as the definition is evaluated.
module MdslSource
  APPS_DIR = File.expand_path('../../apps', __dir__)

  module_function

  # The file of the app the definition in file is based on, or nil.
  def base_file(file)
    base = File.read(file)[/^\s*based_on\s+["'](\w+)["']/, 1]
    return nil unless base

    Dir.glob(File.join(APPS_DIR, '*', '*.mdsl')).find { |path| File.read(path).match?(/^app\s+["']#{base}["']/) } ||
      raise("#{File.basename(file)}: no app '#{base}' to be based on")
  end

  def read(file)
    base = base_file(file)
    base ? "#{read(base)}\n#{File.read(file)}" : File.read(file)
  end

  # The value in effect of a setting written once in a definition: the first
  # capture of pattern's last match, the app's own statement coming after
  # the one of the app it is based on.
  def last(file, pattern)
    read(file).scan(pattern).last&.first
  end

  # The system prompt of the built-in app the file defines, as the app was
  # loaded: whatever the definition puts it together from.
  def system_prompt(file)
    TestAppLoader.load_all_apps
    name = File.read(file)[/^app\s+["']([^"']+)["']/, 1].gsub(/\s+/, '')
    settings = MonadicApp.subclasses.map { |klass| klass.instance_variable_get(:@settings) || {} }
                         .find { |given| (given[:app_name] || given['app_name']).to_s.gsub(/\s+/, '') == name }
    raise "#{File.basename(file)}: no app '#{name}' is loaded" unless settings

    (settings[:initial_prompt] || settings['initial_prompt']).to_s
  end

  # Loads the definition in file after the one it is based on (loaded alone,
  # an app based on another waits for it and defines nothing) and after the
  # Ruby files beside it, whose modules it may name.
  def load(file)
    base = base_file(file)
    load(base) if base
    Dir[File.join(File.dirname(file), '*.rb')].each { |path| require path }
    MonadicDSL::Loader.load(file)
  end

  # names (file names) with the files of the apps based on them.
  def with_based(names)
    based = Dir.glob(File.join(APPS_DIR, '*', '*.mdsl')).select { |path| (base = base_file(path)) && names.include?(File.basename(base)) }
    (names + based.map { |path| File.basename(path) }).sort
  end
end
