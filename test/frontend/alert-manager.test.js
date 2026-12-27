/**
 * Tests for alert-manager.js
 *
 * Status messages and errors.
 */

// Setup DOM and globals
document.body.innerHTML = `
  <div id="status-message"></div>
  <div id="stats-message"></div>
  <div id="monadic-spinner" style="display: none"></div>
  <div id="discourse"></div>
`;

// Mock dependencies
global.getTranslation = function(key, fallback) { return fallback; };
require('../../docker/services/ruby/public/js/monadic/status-bar');

const {
  setAlert,
  setStats,
  clearStatusMessage
} = require('../../docker/services/ruby/public/js/monadic/alert-manager');

describe('alert-manager', () => {
  beforeEach(() => {
    document.getElementById('status-message').innerHTML = '';
    document.getElementById('status-message').className = '';
    document.getElementById('stats-message').innerHTML = '';
    document.getElementById('discourse').innerHTML = '';
    jest.clearAllMocks();
  });

  describe('setAlert', () => {
    it('displays success message in status-message', () => {
      setAlert('<i class="fa"></i> Ready', 'success');
      expect(document.getElementById('status-message').innerHTML).toContain('Ready');
    });

    it('translates CALLING FUNCTIONS message', () => {
      setAlert('CALLING FUNCTIONS', 'progress');
      expect(document.getElementById('status-message').innerHTML).toContain('Calling functions');
    });

    it('translates SEARCHING WEB message', () => {
      setAlert('SEARCHING WEB', 'progress');
      expect(document.getElementById('status-message').innerHTML).toContain('Searching web');
    });

    it('converts generic uppercase messages to sentence case', () => {
      setAlert('SOME LONG STATUS MESSAGE', 'info');
      expect(document.getElementById('status-message').innerHTML).toBe('Some long status message');
    });

    it('leaves a message in a language without capitals as it is', () => {
      setAlert('PDF をこの会話のファイルとして作業画面に置きました。', 'info');
      expect(document.getElementById('status-message').innerHTML).toBe('PDF をこの会話のファイルとして作業画面に置きました。');
      setAlert('已将该 PDF 作为此对话的文件放到工作区。', 'info');
      expect(document.getElementById('status-message').innerHTML).toBe('已将该 PDF 作为此对话的文件放到工作区。');
    });

    it('tells an error as text, not as a card', () => {
      const fail = jest.spyOn(window.StatusBar, 'fail');
      setAlert("<i class='fa-solid fa-circle-exclamation'></i> Something broke", 'error');
      expect(fail).toHaveBeenCalledWith('Something broke');
      setAlert('Unexpected token \'<\', "<!DOCTYPE "... is not valid JSON', 'error');
      expect(fail).toHaveBeenLastCalledWith('Unexpected token \'<\', "<!DOCTYPE "... is not valid JSON');
      setAlert({ content: 'The server said so' }, 'error');
      expect(fail).toHaveBeenLastCalledWith('The server said so');
      expect(document.getElementById('discourse').children).toHaveLength(0);
      fail.mockRestore();
    });
  });

  describe('setStats', () => {
    it('sets stats message HTML', () => {
      setStats('<b>100 tokens</b>');
      expect(document.getElementById('stats-message').innerHTML).toBe('<b>100 tokens</b>');
    });

    it('handles empty string', () => {
      setStats('');
      expect(document.getElementById('stats-message').innerHTML).toBe('');
    });
  });

  describe('clearStatusMessage', () => {
    it('clears status message', () => {
      document.getElementById('status-message').innerHTML = 'test';
      clearStatusMessage();
      expect(document.getElementById('status-message').innerHTML).toBe('');
    });
  });

  describe('exports', () => {
    it('exports alert functions to window', () => {
      expect(window.setAlert).toBe(setAlert);
      expect(window.setStats).toBe(setStats);
    });
  });
});
