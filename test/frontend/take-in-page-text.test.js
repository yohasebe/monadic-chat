/**
 * @jest-environment jsdom
 */
// "Take in the page's text": the page asks the server for the main text of
// the page its browser shows (WORKBENCH_PAGE_TEXT, naming nothing) and puts
// the answer, with the page's title and address, in the message box, for
// the user to read and send; nothing is sent by it. A failure is told by
// the server's reason only. The functions are taken from monadic.js and run
// as they are.
const fs = require('fs');
const path = require('path');

const source = fs.readFileSync(path.join(__dirname, '../../docker/services/ruby/public/js/monadic.js'), 'utf8');

function functionSource(name) {
  const start = source.indexOf(`function ${name}(`);
  if (start < 0) throw new Error(`no ${name} in monadic.js`);
  const from = source.lastIndexOf('\n', start) + 1;
  let depth = 0;
  for (let i = source.indexOf('{', start); i < source.length; i += 1) {
    if (source[i] === '{') depth += 1;
    if (source[i] === '}') {
      depth -= 1;
      if (depth === 0) return source.slice(from, i + 1);
    }
  }
  throw new Error(`${name} does not end`);
}

describe('taking in the page\'s text', () => {
  let alerts;
  let fns;

  beforeEach(() => {
    document.body.innerHTML = '<textarea id="message">Question</textarea><button id="back_to_bottom"></button>';
    alerts = [];
    window.safeWsSend = jest.fn();
    const make = new Function('$id', '$dispatch', 'uiUtils', 'autoResizeFallback', 'setAlert', 'webUIi18n',
      `${functionSource('appendToMessage')}\n${functionSource('takeInPageText')}\n${functionSource('onPageText')}\n` +
      `${functionSource('pageTextFailure')}\nreturn { takeInPageText, onPageText };`);
    fns = make((id) => document.getElementById(id), () => {}, null, () => {},
      (text, kind) => alerts.push([text, kind]), { t: (key) => key });
  });

  afterEach(() => { delete window.safeWsSend; });

  test('asks the server for the page\'s text, naming nothing of it', () => {
    fns.takeInPageText();
    expect(window.safeWsSend.mock.calls).toEqual([[{ message: 'WORKBENCH_PAGE_TEXT' }]]);
  });

  test('puts the title, the address and the text in the message box, and sends nothing', () => {
    const box = document.getElementById('message');
    box.value = '';
    fns.onPageText({ type: 'workbench_page_text', success: true, title: 'A page', url: 'https://example.com/a',
      text: 'First block\n\nSecond block' });
    expect(box.value).toBe('A page\nhttps://example.com/a\n\nFirst block\n\nSecond block');
    box.value = 'Question\n\n\n';
    fns.onPageText({ success: true, title: 'A page', url: 'https://example.com/a', text: 'Text' });
    expect(box.value).toBe('Question\n\nA page\nhttps://example.com/a\n\nText');
    expect(window.safeWsSend).not.toHaveBeenCalled();
    expect(alerts).toEqual([]);
  });

  test('tells a failure by the server\'s reason only', () => {
    const marker = 'mk-secret-words';
    ['browser_busy', 'replying', 'no_browser', 'fetch_empty', 'fetch_failed', marker].forEach((code) => {
      fns.onPageText({ success: false, error: code });
    });
    fns.onPageText({ success: true, text: 42 });
    expect(alerts.map((a) => a[0])).toEqual(['ui.workbench.fetchBusy', 'ui.workbench.replyingLock',
      'ui.workbench.browserClosed', 'ui.workbench.fetchEmpty', 'ui.workbench.fetchFailed', 'ui.workbench.fetchFailed',
      'ui.workbench.fetchFailed']);
    expect(document.getElementById('message').value).toBe('Question');
    expect(window.safeWsSend).not.toHaveBeenCalled();
  });
});
