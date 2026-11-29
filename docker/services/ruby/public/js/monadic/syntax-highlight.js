/**
 * Syntax highlighting helper using highlight.js
 * Abstraction layer for easy library switching in the future
 */

(function(window) {
  'use strict';

  const SyntaxHighlight = {
    /**
     * Apply syntax highlighting to code blocks in container
     * @param {HTMLElement} container - Container element with code blocks
     */
    apply: function(container) {
      if (typeof hljs === 'undefined') {
        console.warn('highlight.js not loaded, skipping syntax highlighting');
        return;
      }

      // Find code blocks that haven't been highlighted yet
      const codeBlocks = container.querySelectorAll('pre code:not(.hljs)');

      codeBlocks.forEach(block => {
        try {
          hljs.highlightElement(block);
        } catch (err) {
          console.error('Failed to highlight code block:', err);
          // The plain code still renders even when highlighting errors out
        }
      });
    }
  };

  // Export to global scope
  window.SyntaxHighlight = SyntaxHighlight;

  // Auto-highlight on DOMContentLoaded
  document.addEventListener('DOMContentLoaded', () => {
    SyntaxHighlight.apply(document.body);
  });

})(window);
