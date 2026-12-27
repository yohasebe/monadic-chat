/**
 * @jest-environment jsdom
 */

/**
 * Tests for ui-utilities.js (vanilla JS version)
 */

// Setup DOM elements needed by the module
document.body.innerHTML = `
  <div id="main" style="height: 500px; overflow: auto;"></div>
  <div id="image-file"></div>
  <div id="imageFile"></div>
  <select id="apps"><option value="chat">Chat</option></select>
`;

// The page's tooltips (the real tooltip.js)
(0, eval)(require('fs').readFileSync(require('path').join(__dirname, '../../docker/services/ruby/public/js/monadic/tooltip.js'), 'utf8'));

// Import the module under test
const uiUtils = require('../../docker/services/ruby/public/js/monadic/ui-utilities');

// Reset all mocks before each test
beforeEach(() => {
  jest.clearAllMocks();
});

describe('UI Utilities', () => {
  describe('autoResize', () => {
    it('should resize textarea based on content', () => {
      const textarea = {
        style: { height: '50px' },
        scrollHeight: 150
      };

      uiUtils.autoResize(textarea, 100);

      expect(textarea.style.height).toBe('150px');
    });

    it('should respect minimum height', () => {
      const textarea = {
        style: { height: '50px' },
        scrollHeight: 80
      };

      uiUtils.autoResize(textarea, 100);

      expect(textarea.style.height).toBe('100px');
    });
  });

  describe('setupTextarea', () => {
    it('should set up event listeners for a textarea', () => {
      const textarea = {
        style: { height: '' },
        scrollHeight: 120,
        addEventListener: jest.fn()
      };

      uiUtils.setupTextarea(textarea, 100);

      expect(textarea.addEventListener).toHaveBeenCalledWith('compositionstart', expect.any(Function));
      expect(textarea.addEventListener).toHaveBeenCalledWith('compositionend', expect.any(Function));
      expect(textarea.addEventListener).toHaveBeenCalledWith('input', expect.any(Function));
      expect(textarea.addEventListener).toHaveBeenCalledWith('focus', expect.any(Function));
    });

    it('should handle IME input correctly', () => {
      const textarea = {
        style: { height: '' },
        scrollHeight: 120,
        addEventListener: jest.fn()
      };

      uiUtils.setupTextarea(textarea, 100);

      const handlers = {};
      textarea.addEventListener.mock.calls.forEach(call => {
        handlers[call[0]] = call[1];
      });

      // Simulate IME composition sequence
      handlers.compositionstart();
      handlers.input();
      handlers.compositionend();

      // No error means it worked
      expect(true).toBe(true);
    });
  });

  describe('setupTooltips', () => {
    it('gives the card header controls with a title their tooltips, shown at once', () => {
      const container = document.createElement('div');
      container.innerHTML = '<div class="card-header"><span title="Test">Hover</span></div><p title="Text">Body</p>';
      document.body.appendChild(container);

      uiUtils.setupTooltips(container);

      const control = container.querySelector('.card-header span');
      expect(window.MonadicTip.get(control)).not.toBeNull();
      expect(window.MonadicTip.get(container.querySelector('p'))).toBeNull();
      window.MonadicTip.disposeWithin(container);
      container.remove();
    });
  });

  describe('cleanupAllTooltips', () => {
    it('hides the tooltip shown, and the controls keep theirs', () => {
      const control = document.createElement('button');
      control.title = 'Test';
      document.body.appendChild(control);
      const tip = window.MonadicTip.attach(control);
      tip.show();
      expect(document.getElementById('monadic-tip').hidden).toBe(false);

      uiUtils.cleanupAllTooltips();

      expect(document.getElementById('monadic-tip').hidden).toBe(true);
      expect(window.MonadicTip.get(control)).toBe(tip);
      tip.dispose();
      control.remove();
    });
  });

});
