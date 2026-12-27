/**
 * @jest-environment jsdom
 *
 * The per-app capability library_save drives UI visibility through a body class + CSS,
 * not through JS `style.display` mutation. This file pins the body-class
 * contract end to end:
 *
 *   - applyAppCapabilityClasses(name) reads window.apps[name] and toggles
 *     `app-cap-kb-save` on <body>.
 *   - The default is ON for apps that haven't declared the flag. Only an explicit `false`
 *     (or "false") disables, mirroring CAPABILITY_DEFAULTS on the Ruby side.
 *
 * The functions live in docker/services/ruby/public/js/monadic.js. We
 * extract them via the same source-slicing pattern used by
 * other source-level tests so the production code is what's actually
 * exercised, not a hand-rolled copy.
 */

const fs = require('fs');
const path = require('path');

function extractFunctionSource(source, name) {
  const startRe = new RegExp(`function\\s+${name}\\s*\\(`);
  const start = source.search(startRe);
  if (start === -1) {
    throw new Error(`Could not locate function ${name}() in source`);
  }
  const openBrace = source.indexOf('{', start);
  let depth = 1;
  let i = openBrace + 1;
  while (i < source.length && depth > 0) {
    const ch = source[i];
    if (ch === '{') depth++;
    else if (ch === '}') depth--;
    i++;
  }
  return source.slice(start, i);
}

describe('applyAppCapabilityClasses (body-class SSOT)', () => {
  let applyAppCapabilityClasses;

  beforeAll(() => {
    const monadicSource = fs.readFileSync(
      path.join(__dirname, '..', '..', 'docker/services/ruby/public/js/monadic.js'),
      'utf8'
    );
    const fnA = extractFunctionSource(monadicSource, 'applyAppCapabilityClasses');
    // eslint-disable-next-line no-new-func
    applyAppCapabilityClasses = new Function(
      `${fnA}; return applyAppCapabilityClasses;`
    )();
    // eslint-disable-next-line no-new-func
  });

  beforeEach(() => {
    document.body.className = '';
    delete window.apps;
  });

  afterEach(() => {
    document.body.className = '';
    delete window.apps;
  });

  describe('applyAppCapabilityClasses', () => {
    it('an app that keeps its chats sets the class', () => {
      window.apps = { Chat: { library_save: true, library_search: true } };
      applyAppCapabilityClasses('Chat');
      const cl = document.body.classList;
      expect(cl.contains('app-cap-kb-save')).toBe(true);
    });

    it('an app that keeps no chats (library_save false) does not', () => {
      window.apps = { Image: { library_save: false, library_search: false } };
      applyAppCapabilityClasses('Image');
      const cl = document.body.classList;
      expect(cl.contains('app-cap-kb-save')).toBe(false);
    });

    it('library_search does not matter to it', () => {
      window.apps = { LiveConversationOpenAI: { library_save: true, library_search: false } };
      applyAppCapabilityClasses('LiveConversationOpenAI');
      const cl = document.body.classList;
      expect(cl.contains('app-cap-kb-save')).toBe(true);
    });

    it('an app that declares nothing keeps its chats', () => {
      window.apps = { CustomLegacy: {} };
      applyAppCapabilityClasses('CustomLegacy');
      const cl = document.body.classList;
      expect(cl.contains('app-cap-kb-save')).toBe(true);
    });

    it('handles string "false" (legacy serialization) the same as boolean false', () => {
      window.apps = { Legacy: { library_save: 'false', library_search: 'false' } };
      applyAppCapabilityClasses('Legacy');
      const cl = document.body.classList;
      expect(cl.contains('app-cap-kb-save')).toBe(false);
    });

    it('clears stale classes when switching from a KB app to an artifact app', () => {
      window.apps = {
        Mail: { library_save: false, library_search: false },
        Image: { library_save: false, library_search: false }
      };
      applyAppCapabilityClasses('Mail');
      applyAppCapabilityClasses('Image');
      expect(document.body.classList.contains('app-cap-kb-save')).toBe(false);
    });

    it('offers hiding words only in an app that declares anonymize', () => {
      window.apps = { Chat: { anonymize: true }, Legacy: { anonymize: 'true' }, Code: { anonymize: false }, Other: {} };
      const offers = (name) => {
        applyAppCapabilityClasses(name);
        return document.body.classList.contains('app-cap-anonymize');
      };
      expect([offers('Chat'), offers('Legacy'), offers('Code'), offers('Other')]).toEqual([true, true, false, false]);
      const css = fs.readFileSync(path.join(__dirname, '../../docker/services/ruby/public/css/monadic.css'), 'utf8');
      expect(css).toContain('body:not(.app-cap-anonymize) #anonymize { display: none !important; }');
    });

    it('hides the record of the chat for an app that keeps no chats', () => {
      const css = fs.readFileSync(path.join(__dirname, '../../docker/services/ruby/public/css/monadic.css'), 'utf8');
      expect(css).toContain('body:not(.app-cap-kb-save) #library-draft-conversation { display: none; }');
    });

    it('no-ops safely when appName is null / unknown (does not toggle any class)', () => {
      document.body.classList.add('app-cap-kb-save'); // pre-existing state we should not touch
      window.apps = {};
      applyAppCapabilityClasses(null);
      expect(document.body.classList.contains('app-cap-kb-save')).toBe(true);
      applyAppCapabilityClasses('NotInApps');
      expect(document.body.classList.contains('app-cap-kb-save')).toBe(true);
    });
  });
});

describe('fillBehaviors (the Behavior select)', () => {
  let fillBehaviors;

  beforeAll(() => {
    require('../../docker/services/ruby/public/js/monadic/dom-helpers.js');
    const monadicSource = fs.readFileSync(
      path.join(__dirname, '..', '..', 'docker/services/ruby/public/js/monadic.js'),
      'utf8'
    );
    // eslint-disable-next-line no-new-func
    fillBehaviors = new Function(`${extractFunctionSource(monadicSource, 'fillBehaviors')}; return fillBehaviors;`)();
  });

  beforeEach(() => {
    document.body.innerHTML = '<div id="behavior-container"><label for="behavior">Behavior</label><select id="behavior"></select></div>';
  });

  const values = () => [...document.getElementById('behavior').options].filter((option) => !option.disabled).map((option) => option.value);

  const select = () => document.getElementById('behavior');
  const label = () => document.querySelector('label[for="behavior"]');

  it('lets the user choose none or a behavior the app names, leaving out a name it does not know', () => {
    fillBehaviors('iteration,something-else');
    expect(values()).toEqual(['', 'iteration']);
    expect(select().value).toBe('');
    expect(select().disabled).toBe(false);
    expect(label().dataset.i18n).toBe('ui.behavior');
    expect(select().dataset.i18nTitle).toBe('ui.behaviorHelp');
  });

  it('lists a behavior the app does not offer, not to be chosen, and says so', () => {
    fillBehaviors('accumulation,facilitation', 'iteration');
    const options = [...select().options];
    expect(options.map((option) => [option.value, option.disabled])).toEqual(
      [['', false], ['iteration', true], ['accumulation', false], ['facilitation', false]]
    );
    expect(options[1].dataset.i18n).toBe('ui.behaviorIterationUnavailable');
    expect(options[1].textContent).toBe('Iteration (not available with this provider)');
    expect(select().value).toBe('');
  });

  it('shows the one way an app always works, and says that it is fixed', () => {
    fillBehaviors(undefined, 'iteration', 'accumulation');
    expect(values()).toEqual(['accumulation']);
    expect(select().value).toBe('accumulation');
    expect(select().disabled).toBe(true);
    expect(label().dataset.i18n).toBe('ui.behaviorFixed');
    expect(select().dataset.i18nTitle).toBe('ui.behaviorFixedHelp');
  });

  it('shows none as fixed in an app that names no behavior, or one it does not know', () => {
    [undefined, 'something-else'].forEach((fixed) => {
      fillBehaviors(undefined, undefined, fixed);
      expect(values()).toEqual(['']);
      expect(select().options[0].dataset.i18n).toBe('ui.behaviorNone');
      expect(select().disabled).toBe(true);
    });
  });

  it('can be chosen from again after an app where it was fixed', () => {
    fillBehaviors(undefined, undefined, 'accumulation');
    fillBehaviors('iteration,accumulation', '');
    expect(values()).toEqual(['', 'iteration', 'accumulation']);
    expect(select().value).toBe('');
    expect(select().disabled).toBe(false);
  });

  it('keeps the one chosen while the app offers it, and drops it when it does not', () => {
    fillBehaviors('iteration');
    document.getElementById('behavior').value = 'iteration';
    fillBehaviors('iteration');
    expect(document.getElementById('behavior').value).toBe('iteration');
    fillBehaviors('');
    expect(document.getElementById('behavior').value).toBe('');
  });

  it('chooses the one given as kept while the app offers it, over the one chosen', () => {
    fillBehaviors('iteration', 'iteration');
    expect(document.getElementById('behavior').value).toBe('iteration');
    fillBehaviors('iteration', '');
    expect(document.getElementById('behavior').value).toBe('');
    fillBehaviors('', 'iteration');
    expect(document.getElementById('behavior').value).toBe('');
  });
});
