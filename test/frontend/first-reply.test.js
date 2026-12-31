/**
 * @jest-environment jsdom
 */
const fs = require('fs');
const path = require('path');

// The first reply of a chat that begins with the assistant.
describe('first reply', () => {
  let first;
  let done;
  let resume;

  const steps = (fresh = true) => ({
    fresh: () => fresh,
    stay: (view) => done.push(view ? `stay:${view}` : 'stay'),
    begin: () => done.push('begin'),
    send: () => done.push('send')
  });

  beforeEach(() => {
    jest.resetModules();
    done = [];
    resume = null;
    delete window.WordTable;
    delete window.OwnInstructions;
    first = require('../../docker/services/ruby/public/js/monadic/first-reply.js');
  });

  it('takes a chat for begun once something was said, not for its system prompt', () => {
    expect(first.begun([])).toBe(false);
    expect(first.begun(undefined)).toBe(false);
    expect(first.begun([{ role: 'system', text: 'prompt' }])).toBe(false);
    expect(first.begun([{ role: 'system', text: 'prompt' }, { role: 'user', text: 'hello' }])).toBe(true);
    expect(first.begun([{ role: 'assistant', text: 'hello' }])).toBe(true);
    expect(first.begun([{ role: 'system', text: 'prompt' }, { role: 'system', text: 'added by the user' }])).toBe(true);
  });

  it('is asked for at once when nothing waits', () => {
    expect(first.request(steps())).toBe('asked');
    expect(done).toEqual(['begin', 'send']);
  });

  it('waits with the message box while words are being decided, and is asked for once they are taken', () => {
    let waiting = true;
    window.WordTable = { holdSend: (again) => { resume = again; return waiting; } };
    expect(first.request(steps())).toBe('held');
    expect(done).toEqual(['stay']);
    waiting = false;
    resume();
    expect(done).toEqual(['stay', 'begin', 'send']);
  });

  it('is asked again of the panel when it is taken up, and waits again if something else waits', () => {
    window.WordTable = { holdSend: (again) => { resume = again; return true; } };
    first.request(steps());
    resume();
    expect(done).toEqual(['stay', 'stay']);
  });

  it('is not asked for with an additional system prompt over the limit', () => {
    window.OwnInstructions = { tooLong: () => true };
    expect(first.request(steps())).toBe('too_long');
    expect(done).toEqual(['stay:settings']);
  });

  it('is not asked for once the chat has a message', () => {
    window.WordTable = { holdSend: () => { throw new Error('not asked'); } };
    expect(first.request(steps(false))).toBe('gone');
    expect(done).toEqual([]);
  });

  it('is the only way the page asks for a reply before the first message', () => {
    const source = fs.readFileSync(path.join(__dirname, '../../docker/services/ruby/public/js/monadic.js'), 'utf8');
    const flagged = source.split('params["initiate_from_assistant"] = true;').length - 1;
    expect(flagged).toBe(1);
    const at = source.indexOf('params["initiate_from_assistant"] = true;');
    const before = source.slice(source.lastIndexOf('window.FirstReply.request({', at), at);
    expect(before).toContain('send: () => {');
    expect(before.split('window.FirstReply.request({').length - 1).toBe(1);
  });
});
