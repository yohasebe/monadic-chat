const { createSecretDelivery, sharePreparation } = require('../../app/secret_delivery');
const { startedAtFrom } = require('../../app/op_references');

const FIRST = '2026-01-01T00:00:00.000000000Z';
const SECOND = '2026-01-01T00:05:00.000000000Z';
const DONE = (startedAt) => ({ status: 'done', startedAt });
const RETRY = { status: 'retry', startedAt: null };

// A stand-in for monadic.sh and the Ruby container: the container holds
// what was handed to it until it starts again, and deliver-app-secret
// starts it again only when it holds another value. Each call is recorded
// with the input it was given.
function setup({ values = false, references = values, held = null } = {}) {
  const calls = [];
  const warned = [];
  const logged = [];
  const state = { startedAt: FIRST, held, restarts: 0, appSecret: {}, opValues: { code: 0 }, prepared: 0 };
  const restart = (to) => { state.startedAt = to; state.held = null; state.restarts += 1; };
  const run = async (subcommand, input) => {
    calls.push([subcommand, input]);
    if (subcommand === 'ruby-started-at') return { code: 0, stdout: state.startedAt ? `${state.startedAt}\n` : '' };
    if (subcommand === 'deliver-app-secret') {
      const how = state.appSecret;
      if (how.throws) throw new Error('spawn failed');
      if (how.code) return { code: how.code, stdout: '' };
      if (state.held && state.held !== input) restart(SECOND);
      state.held = input;
      if ('answerLost' in how) return { code: 0, stdout: how.answerLost };
      return { code: 0, stdout: `${state.startedAt}\n` };
    }
    if (state.opValues.restartsDuring) restart(SECOND);
    return { code: state.opValues.code, stdout: '' };
  };
  const secretCache = { deliveredFor: null, hasReferences: () => references, payload: () => (values ? 'KEY=value-of-the-test' : '{}') };
  const delivery = createSecretDelivery({
    run,
    startedAtFrom,
    appSecret: { current: () => 'secret-of-the-test' },
    secretCache,
    prepare: async () => {
      state.prepared += 1;
      calls.push(['prepare', '']);
      if (state.prepareThrows) throw new Error('could not read');
    },
    warn: (key) => warned.push(key),
    log: (text) => logged.push(text)
  });
  const sent = (subcommand) => calls.filter(([name]) => name === subcommand);
  return { delivery, state, secretCache, calls, sent, warned, logged };
}

describe('handing the Ruby container the app\'s secret', () => {
  test('asks again while the container is not running', async () => {
    const t = setup();
    t.state.startedAt = null;

    expect(await t.delivery.deliverIfNeeded()).toEqual(RETRY);
    expect(t.sent('deliver-app-secret')).toHaveLength(0);
  });

  test('delivers on stdin once per start, and is done on every later call', async () => {
    const t = setup();

    expect(await t.delivery.deliverIfNeeded()).toEqual(DONE(FIRST));
    expect(await t.delivery.deliverIfNeeded()).toEqual(DONE(FIRST));
    expect(t.sent('deliver-app-secret')).toEqual([['deliver-app-secret', 'secret-of-the-test']]);
    expect(t.sent('deliver-secrets')).toHaveLength(0);
  });

  test('delivers again when the container has started again', async () => {
    const t = setup();
    await t.delivery.deliverIfNeeded();
    t.state.startedAt = SECOND;
    t.state.held = null;

    expect(await t.delivery.deliverIfNeeded()).toEqual(DONE(SECOND));
    expect(t.sent('deliver-app-secret')).toHaveLength(2);
  });

  test('takes over a container that holds another run\'s secret with one restart', async () => {
    const t = setup({ held: 'secret-of-another-run' });

    expect(await t.delivery.deliverIfNeeded()).toEqual(DONE(SECOND));
    expect(await t.delivery.deliverIfNeeded()).toEqual(DONE(SECOND));
    expect(t.state.restarts).toBe(1);
    expect(t.sent('deliver-app-secret')).toHaveLength(1);
  });

  test.each([
    ['nothing', ''],
    ['a banner', 'Welcome to the shell\n'],
    ['a time cut short', '2026-01-01T00:00\n']
  ])('does not restart the container when the answer to a delivery was %s', async (_name, answerLost) => {
    const t = setup();
    t.state.appSecret = { answerLost };
    expect(await t.delivery.deliverIfNeeded()).toEqual(RETRY);
    expect(await t.delivery.deliverIfNeeded()).toEqual(RETRY);
    t.state.appSecret = {};

    expect(await t.delivery.deliverIfNeeded()).toEqual(DONE(FIRST));
    expect(t.state.restarts).toBe(0);
  });

  test('asks again after a failure or an exception, and says nothing of the value', async () => {
    const t = setup();
    t.state.appSecret = { code: 1 };
    expect(await t.delivery.deliverIfNeeded()).toEqual(RETRY);
    t.state.appSecret = { throws: true };
    expect(await t.delivery.deliverIfNeeded()).toEqual(RETRY);
    t.state.appSecret = {};
    expect(await t.delivery.deliverIfNeeded()).toEqual(DONE(FIRST));

    expect(t.logged).toHaveLength(2);
    expect(t.logged.join(' ')).not.toContain('secret-of-the-test');
  });

  test('says the container was stopped when it was built before the check, and hands it no values', async () => {
    const t = setup({ values: true });
    t.state.appSecret = { code: 3 };

    expect(await t.delivery.deliverIfNeeded()).toEqual({ status: 'stopped', startedAt: null });
    expect(t.warned).toEqual(['messages.requestCheckStaleContainer']);
    expect(t.sent('deliver-secrets')).toHaveLength(0);
  });

  test('reads the 1Password values before the secret, once per start, and hands them after it', async () => {
    const t = setup({ values: true });

    expect(await t.delivery.deliverIfNeeded()).toEqual(DONE(FIRST));
    expect(t.calls.map(([name]) => name))
      .toEqual(['ruby-started-at', 'prepare', 'deliver-app-secret', 'deliver-secrets', 'ruby-started-at']);
    expect(t.secretCache.deliveredFor).toBe(FIRST);
    expect(await t.delivery.deliverIfNeeded()).toEqual(DONE(FIRST));
    expect(t.state.prepared).toBe(1);
  });

  test('does not read the 1Password values again while a delivery to the same start is retried', async () => {
    const t = setup({ values: true });
    t.state.appSecret = { code: 1 };
    await t.delivery.deliverIfNeeded();
    await t.delivery.deliverIfNeeded();

    expect(t.state.prepared).toBe(1);
  });

  test('prepares again after a preparation that ended in an exception', async () => {
    const t = setup({ values: true });
    t.state.prepareThrows = true;
    expect(await t.delivery.deliverIfNeeded()).toEqual(RETRY);
    expect(t.sent('deliver-app-secret')).toHaveLength(0);
    t.state.prepareThrows = false;

    expect(await t.delivery.deliverIfNeeded()).toEqual(DONE(FIRST));
    expect(t.state.prepared).toBe(2);
  });

  test('tells a container whose references gave no value that there is none', async () => {
    const t = setup({ references: true, values: false });

    expect(await t.delivery.deliverIfNeeded()).toEqual(DONE(FIRST));
    expect(t.sent('deliver-secrets')).toEqual([['deliver-secrets', '{}']]);
  });

  test('is not done until the 1Password values are handed over too', async () => {
    const t = setup({ values: true });
    t.state.opValues = { code: 1 };
    expect(await t.delivery.deliverIfNeeded()).toEqual(RETRY);
    expect(await t.delivery.deliverIfNeeded()).toEqual(RETRY);
    t.state.opValues = { code: 0 };
    expect(await t.delivery.deliverIfNeeded()).toEqual(DONE(FIRST));

    expect(t.sent('deliver-app-secret')).toHaveLength(1);
    expect(t.sent('deliver-secrets')).toHaveLength(3);
  });

  test('does not count values handed to a container that started again meanwhile', async () => {
    const t = setup({ values: true });
    t.state.opValues = { code: 0, restartsDuring: true };
    expect(await t.delivery.deliverIfNeeded()).toEqual(RETRY);
    expect(t.secretCache.deliveredFor).toBeNull();
    t.state.opValues = { code: 0 };

    expect(await t.delivery.deliverIfNeeded()).toEqual(DONE(SECOND));
    expect(t.secretCache.deliveredFor).toBe(SECOND);
  });

  test('runs one delivery at a time', async () => {
    const t = setup();
    const both = await Promise.all([t.delivery.deliverIfNeeded(), t.delivery.deliverIfNeeded()]);

    expect(both.map(({ status }) => status).sort()).toEqual(['done', 'retry']);
    expect(t.sent('deliver-app-secret')).toHaveLength(1);
  });
});

describe('reading the 1Password values from more than one place', () => {
  const reading = () => {
    let release;
    const read = jest.fn(() => new Promise((resolve) => { release = resolve; }));
    return { read, release: () => release() };
  };

  test('joins the reading under way', async () => {
    const { read, release } = reading();
    const preparation = sharePreparation(read);
    const all = [preparation.always(), preparation.once(), preparation.always()];
    await Promise.resolve();
    release();
    await Promise.all(all);

    expect(read).toHaveBeenCalledTimes(1);
  });

  test('once() does not read again after a reading finished, always() does', async () => {
    const read = jest.fn(async () => {});
    const preparation = sharePreparation(read);
    await preparation.always();
    await preparation.once();
    expect(read).toHaveBeenCalledTimes(1);

    await preparation.always();
    expect(read).toHaveBeenCalledTimes(2);
  });

  test('once() reads when nothing has been read, and again after a failure', async () => {
    const read = jest.fn().mockRejectedValueOnce(new Error('could not read')).mockResolvedValue();
    const preparation = sharePreparation(read);
    await expect(preparation.once()).rejects.toThrow('could not read');
    await preparation.once();

    expect(read).toHaveBeenCalledTimes(2);
  });
});
