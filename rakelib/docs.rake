# frozen_string_literal: true

# Documentation server
desc "Start docsify documentation server"
task :docs do
  puts "Starting docsify documentation server..."
  puts "Documentation will be available at: http://localhost:3000"
  puts "Press Ctrl+C to stop the server"
  sh "docsify serve ./docs"
end
