const { EventEmitter } = require('events');
const fs = require('fs');
const path = require('path');
const helpData = require('../../app/help_data');

// A request function that answers with status and body, or fails.
function answering(status, body) {
  const calls = [];
  const request = (options, onResponse) => {
    calls.push(options);
    const req = new EventEmitter();
    req.destroy = () => {};
    req.end = () => {
      if (status === null) return req.emit('error', new Error('refused'));
      const res = new EventEmitter();
      res.statusCode = status;
      res.setEncoding = () => {};
      onResponse(res);
      res.emit('data', typeof body === 'string' ? body : JSON.stringify(body));
      res.emit('end');
    };
    return req;
  };
  return { request, calls };
}

describe('help data of the running server', () => {
  describe('snapshot', () => {
    it('keeps the state alone for a state at rest', () => {
      expect(helpData.snapshot({ state: 'installed', searchable: true, reason: 'x' })).toEqual({ state: 'installed' });
    });

    it('gives the stage of an installation, with counts while it loads', () => {
      const loading = { state: 'installing', progress: { stage: 'loading', processed: 3, total: 9 } };
      expect(helpData.snapshot(loading)).toEqual({ state: 'installing', stage: 'loading', processed: 3, total: 9 });
      const verifying = { state: 'installing', progress: { stage: 'verifying', processed: 9, total: 9 } };
      expect(helpData.snapshot(verifying)).toEqual({ state: 'installing', stage: 'verifying' });
    });

    it('leaves out a stage or a count it does not know', () => {
      expect(helpData.snapshot({ state: 'installing', progress: { stage: 'other' } })).toEqual({ state: 'installing' });
      const odd = { state: 'installing', progress: { stage: 'loading', processed: '3', total: 9 } };
      expect(helpData.snapshot(odd)).toEqual({ state: 'installing', stage: 'loading' });
    });

    it('says when the last installation failed', () => {
      const shown = helpData.snapshot({ state: 'not_installed', last_attempt: { state: 'failed', reason: 'x' } });
      expect(shown).toEqual({ state: 'not_installed', lastFailed: true });
    });

    it('is unavailable for a state it does not know', () => {
      expect(helpData.snapshot({ state: 'other' })).toEqual({ state: 'unavailable' });
      expect(helpData.snapshot(null)).toEqual({ state: 'unavailable' });
    });
  });

  describe('status', () => {
    it("asks the server at its loopback address", async () => {
      const { request, calls } = answering(200, { state: 'not_installed' });
      await expect(helpData.status({ request })).resolves.toEqual({ state: 'not_installed' });
      expect(calls[0]).toMatchObject({ host: '127.0.0.1', port: 4567, method: 'GET', path: '/help/database/status' });
    });

    it('is unavailable when the server does not answer, or answers with something else', async () => {
      await expect(helpData.status(answering(null))).resolves.toEqual({ state: 'unavailable' });
      await expect(helpData.status(answering(503, { state: 'installed' }))).resolves.toEqual({ state: 'unavailable' });
      await expect(helpData.status(answering(200, 'not json'))).resolves.toEqual({ state: 'unavailable' });
    });
  });

  describe('what the server sends', () => {
    it('is not read past its limit', async () => {
      await expect(helpData.status(answering(200, JSON.stringify({ state: 'installed', pad: 'x'.repeat(70 * 1024) }))))
        .resolves.toEqual({ state: 'unavailable' });
    });

    it('is not taken when it is not an object', async () => {
      await expect(helpData.status(answering(200, 'null'))).resolves.toEqual({ state: 'unavailable' });
      await expect(helpData.install({ ...answering(202, 'null'), wait: 0 })).resolves.toBe('failed');
      await expect(helpData.install({ ...answering(409, '3'), wait: 0 })).resolves.toBe('failed');
    });
  });

  describe('the settings window', () => {
    // The two handlers of main.js, registered with the given sender check.
    const handlers = (isSettingsSender, module) => {
      const source = fs.readFileSync(path.join(__dirname, '../../app/main.js'), 'utf8');
      const lines = source.match(/^ipcMain\.handle\('help-data-(status|install)'.*$/gm);
      const registered = {};
      new Function('ipcMain', 'isSettingsSender', 'helpData', lines.join('\n'))(
        { handle: (name, handler) => { registered[name] = handler; } }, isSettingsSender, module);
      return registered;
    };
    const module = { status: jest.fn(() => 'state'), install: jest.fn(() => 'started') };

    beforeEach(() => jest.clearAllMocks());

    it('is the only window that is answered', () => {
      const registered = handlers(() => false, module);
      expect(Object.keys(registered)).toEqual(['help-data-status', 'help-data-install']);
      expect(registered['help-data-status']({})).toBeNull();
      expect(registered['help-data-install']({})).toBeNull();
      expect(module.status).not.toHaveBeenCalled();
      expect(module.install).not.toHaveBeenCalled();
    });

    it('is answered by the server', () => {
      const registered = handlers(() => true, module);
      expect(registered['help-data-status']({})).toBe('state');
      expect(registered['help-data-install']({})).toBe('started');
    });
  });

  describe('settled', () => {
    // A request function whose answers follow the given states, the last one repeating.
    const stateAfterState = (...states) => {
      let asked = 0;
      const request = (options, onResponse) => {
        const state = states[Math.min(asked, states.length - 1)];
        asked += 1;
        return answering(state ? 200 : null, { state }).request(options, onResponse);
      };
      return { request, asked: () => asked };
    };

    it('asks again while the service is unavailable', async () => {
      const server = stateAfterState(null, null, 'not_installed');
      await expect(helpData.settled({ request: server.request, wait: 0 })).resolves.toEqual({ state: 'not_installed' });
      expect(server.asked()).toBe(3);
    });

    it('asks once when the service answers', async () => {
      const server = stateAfterState('installed');
      await expect(helpData.settled({ request: server.request, wait: 0 })).resolves.toEqual({ state: 'installed' });
      expect(server.asked()).toBe(1);
    });

    it('stops asking after the given number of tries', async () => {
      const server = stateAfterState(null);
      await expect(helpData.settled({ request: server.request, wait: 0, tries: 4 })).resolves.toEqual({ state: 'unavailable' });
      expect(server.asked()).toBe(4);
    });
  });

  describe('install', () => {
    it('is started when the server accepts it', async () => {
      const { request, calls } = answering(202, { accepted: true, state: 'installing' });
      await expect(helpData.install({ request })).resolves.toBe('started');
      expect(calls[0]).toMatchObject({ method: 'POST', path: '/help/database/install' });
    });

    it('is busy when the server says to ask again', async () => {
      await expect(helpData.install(answering(409, { accepted: false, retryable: true }))).resolves.toBe('busy');
    });

    it('is failed when the server refuses it', async () => {
      const refusing = answering(409, { accepted: false });
      await expect(helpData.install({ ...refusing, wait: 0 })).resolves.toBe('failed');
      expect(refusing.calls.length).toBe(1);
      const odd = answering(400, { error: 'x' });
      await expect(helpData.install({ ...odd, wait: 0 })).resolves.toBe('failed');
      expect(odd.calls.length).toBe(1);
    });

    it('asks once more when the server does not answer or is not ready', async () => {
      for (const server of [answering(null), answering(503, { accepted: false, retryable: true })]) {
        await expect(helpData.install({ ...server, wait: 0 })).resolves.toBe('failed');
        expect(server.calls.length).toBe(2);
      }
    });

    it('is started when the second try is accepted', async () => {
      let asked = 0;
      const request = (options, onResponse) => {
        asked += 1;
        return (asked === 1 ? answering(null) : answering(202, { accepted: true })).request(options, onResponse);
      };
      await expect(helpData.install({ request, wait: 0 })).resolves.toBe('started');
      expect(asked).toBe(2);
    });
  });
});
