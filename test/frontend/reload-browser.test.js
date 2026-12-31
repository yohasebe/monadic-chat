// Loading the page or making its connection again in a real browser: the app,
// the model and the other choices of the session come back, the chat stays,
// and the server is neither told of an app other than the session's nor asked
// for a reset (it would begin a new chat). Driven
// by support/reload-browser.mjs in a child process; a run that does not finish
// is a failure.
const path = require('path');
const { spawnSync } = require('child_process');

describe('Loading the page again', () => {
  let r;

  beforeAll(() => {
    const run = spawnSync(process.execPath, [path.join(__dirname, 'support/reload-browser.mjs')], { encoding: 'utf8', timeout: 110000, maxBuffer: 1 << 26 });
    if (run.error || run.signal || run.status !== 0) {
      throw new Error(`the browser run did not end well (${run.error || run.signal || run.status}): ${(run.stderr || '').slice(-2000)}`);
    }
    const line = (run.stdout || '').split('\n').find((l) => l.startsWith('RESULT '));
    if (!line) throw new Error(`the browser run gave no result: ${(run.stderr || '').slice(-2000)}`);
    r = JSON.parse(line.slice('RESULT '.length));
  }, 120000);

  const tellsOnly = (result, app, model) => {
    result.sent.forEach((said) => expect([said.app_name, said.model]).toEqual([app, model]));
    expect(result.sent.filter((said) => said.reason === 'app_change')).toEqual([]);
    expect(result.resets).toBe(0);
  };

  test('no case leaves an error on the page', () => {
    Object.entries(r).forEach(([name, result]) => expect([name, result.errors]).toEqual([name, []]));
  });

  test('a new session starts in the first app as it is defined, and the server learns of it', () => {
    const { fresh } = r;
    expect(fresh).toMatchObject({ app: 'ChatOpenAI', model: fresh.models[0], effort: 'low', contextSize: null, keptApp: 'ChatOpenAI' });
    expect(fresh.session).toMatchObject({ app_name: 'ChatOpenAI', model: fresh.models[0] });
    expect(fresh.sent.filter((said) => said.reason === 'app_change')).toHaveLength(1);
    expect(new Set(fresh.sent.map((said) => said.app_name))).toEqual(new Set(['ChatOpenAI']));
  });

  test.each([
    ['before a chat', 'chosen', 0], ['in a chat', 'chosenInChat', 2],
    ['when the settings come late', 'lateSettings', 2], ['when they come before the page is ready', 'latePage', 2]
  ])('the choices of the session come back: %s', (_, name, cards) => {
    const result = r[name];
    const choices = { app: 'OtherOpenAI', model: result.models[1], effort: 'high', easySubmit: true, contextSize: 5 };
    expect(result.before).toMatchObject(choices);
    expect(result).toMatchObject({ ...choices, prompt: 'prompt of OtherOpenAI', cards });
    expect(result.session).toMatchObject({ app_name: 'OtherOpenAI', model: result.models[1], reasoning_effort: 'high' });
    expect(result.serverMessages).toBe(cards ? 3 : 0);
    expect(result.begun).toBe(1); // when the app was chosen, before the reload
    tellsOnly(result, 'OtherOpenAI', result.models[1]);
  });

  test("a chat the server has in an app other than the tab's is shown and kept", () => {
    const { otherOnServer } = r;
    expect(otherOnServer).toMatchObject({
      app: 'ThirdOpenAI', model: otherOnServer.models[0], effort: 'high', behavior: 'iteration', autoSpeech: true,
      contextSize: 7, cards: 2, serverMessages: 3, begun: 0, keptApp: 'ThirdOpenAI'
    });
    tellsOnly(otherOnServer, 'ThirdOpenAI', otherOnServer.models[0]);
  });

  test('a second answer beside the first changes nothing', () => {
    const { twoAnswers } = r;
    expect(twoAnswers).toMatchObject({ app: 'ChatOpenAI', model: twoAnswers.models[1], effort: 'high', cards: 2, serverMessages: 3, begun: 0 });
    tellsOnly(twoAnswers, 'ChatOpenAI', twoAnswers.models[1]);
  });

  test.each([
    ['in another app', 'connectedAgain', 'ThirdOpenAI'], ['in the app shown, with newer settings', 'connectedAgainNewer', 'ChatOpenAI']
  ])("a connection made again shows the server's session: %s", (_, name, app) => {
    const result = r[name];
    const shown = { app, model: result.models[1], effort: 'high', behavior: 'iteration', autoSpeech: true };
    expect(result).toMatchObject({ ...shown, cards: 2, serverMessages: 3, begun: 0, keptApp: app, sent: [], resets: 0 });
    expect(result.penalty).toBeNull();
    expect(result.session).toMatchObject({ app_name: app, model: result.models[1], reasoning_effort: 'high' });
  });

  test('a value the session has and the form does not is taken when the connection is made again', () => {
    expect(r.connectedAgainLonger).toMatchObject({ app: 'ChatOpenAI', contextSize: 7, cards: 2, begun: 0, sent: [], resets: 0 });
  });

  test("two answers crossing each other leave the server's session as it is", () => {
    const { crossedAnswers } = r;
    expect(crossedAnswers).toMatchObject({ app: 'ThirdOpenAI', model: crossedAnswers.models[1], cards: 2, serverMessages: 3, begun: 0, sent: [], resets: 0 });
    expect(crossedAnswers.session.app_name).toBe('ThirdOpenAI');
  });

  test('a session the server has no settings of takes the app and the model of the tab', () => {
    const { onlyTheTab } = r;
    expect(onlyTheTab).toMatchObject({ app: 'ChatOpenAI', model: onlyTheTab.models[1] });
    expect(onlyTheTab.session).toMatchObject({ app_name: 'ChatOpenAI', model: onlyTheTab.models[1] });
  });

  test('another app chosen afterwards starts as it is defined', () => {
    expect(r.otherAppAfter).toMatchObject({ app: 'OtherOpenAI', model: r.otherAppAfter.models[0], effort: 'low', contextSize: 5 });
  });

  test("a model not offered any more gives way to the app's own", () => {
    expect(r.modelGone).toMatchObject({ app: 'ChatOpenAI', model: r.modelGone.models[0], effort: 'high' });
    tellsOnly(r.modelGone, 'ChatOpenAI', r.modelGone.models[0]);
  });

  test('a chat in an app not there any more is kept until the user chooses another app', () => {
    const { appGone } = r;
    expect(appGone.before).toMatchObject({ app: 'ChatOpenAI', cards: 2, serverMessages: 3, begun: 0, sent: [], resets: 0 });
    expect(appGone.before.session.app_name).toBe('GoneApp');
    const asks = { asked: true, frames: [] };
    expect(appGone.pressed).toEqual({ start: asks, send: asks, ai_user: asks, 'the app shown': asks });
    expect(appGone).toMatchObject({ app: 'OtherOpenAI', model: appGone.models[0], effort: 'low' });
    expect(appGone.session.app_name).toBe('OtherOpenAI');
  });

  test('starting before the messages of such a chat are there asks as well', () => {
    const { startBeforeMessages } = r;
    expect(startBeforeMessages).toMatchObject({ asked: true, cards: 2, serverMessages: 3, begun: 0, sent: [], resets: 0 });
    expect(startBeforeMessages.session.app_name).toBe('GoneApp');
  });

  test('going on in the app shown, once confirmed, begins a new chat there', () => {
    const { appGoneConfirmed } = r;
    expect(appGoneConfirmed).toMatchObject({ app: 'ChatOpenAI', cards: 0, serverMessages: 0, resets: 1 });
    expect(appGoneConfirmed.session).toMatchObject({ app_name: 'ChatOpenAI', model: appGoneConfirmed.models[0] });
  });

  test('a reset starts the app shown as it is defined', () => {
    expect(r.reset).toMatchObject({ app: 'ChatOpenAI', model: r.reset.models[0], effort: 'low', cards: 0 });
    expect(r.reset.session).toMatchObject({ app_name: 'ChatOpenAI', model: r.reset.models[0] });
  });

  test('a chat taken in is shown in its app with its model', () => {
    expect(r.takenIn).toMatchObject({ app: 'OtherOpenAI', model: r.takenIn.models[1], cards: 2, serverMessages: 3 });
  });

  test('a server started again takes what the open page shows', () => {
    expect(r.restarted).toMatchObject({ app: 'ChatOpenAI', model: r.restarted.models[1] });
    expect(r.restarted.session).toMatchObject({ app_name: 'ChatOpenAI', model: r.restarted.models[1] });
  });

  test('leaving a chat for another app, when not confirmed, changes nothing after a reload either', () => {
    const { cancelled } = r;
    expect(cancelled.asked).toBe(true);
    [cancelled.after, cancelled].forEach((state) => {
      expect(state).toMatchObject({ app: 'ChatOpenAI', cards: 2, keptApp: 'ChatOpenAI', serverMessages: 3, begun: 0 });
    });
  });
});
