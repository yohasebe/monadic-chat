require_relative '../../lib/monadic/shared_tools/syntax_tree'

# The tools of Syntax Tree (provider-independent)
module SyntaxTreeTools
  include MonadicHelper
  include MonadicSharedTools::FileOperations
  include MonadicSharedTools::SyntaxTree::Tools
end

# OpenAI version uses shared tools
class SyntaxTreeOpenAI < MonadicApp
  include OpenAIHelper
  include SyntaxTreeTools
end

# Claude version uses shared tools
class SyntaxTreeClaude < MonadicApp
  include ClaudeHelper
  include SyntaxTreeTools
end
