/**
 * @jest-environment jsdom
 */

/**
 * A rejected LazyLoader promise must not veto retries forever.
 * With no CDN fallback (maxgraph), a cached rejection would be a permanent
 * dead end — the viewer would stay an empty frame with no way forward.
 */

const fs = require('fs');
const path = require('path');

function loadLazyLoader() {
  const filePath = path.join(__dirname, '../../docker/services/ruby/public/js/monadic/lazy-loader.js');
  eval(fs.readFileSync(filePath, 'utf8'));
}

describe('LazyLoader failure eviction', () => {
  beforeEach(() => {
    document.head.innerHTML = '';
    delete window.LazyLoader;
    delete window.maxgraph;
  });

  it('evicts a rejected load so the next call retries instead of reusing it', async () => {
    loadLazyLoader();
    const p1 = window.LazyLoader.maxgraph();
    // jsdom does not execute scripts: fail the load.
    let scripts = document.head.querySelectorAll('script');
    expect(scripts.length).toBe(1);
    scripts[0].onerror();
    await expect(p1).rejects.toThrow(/Failed to load maxgraph/);

    // Let the eviction .catch run.
    await Promise.resolve();

    // The next call must append a NEW script (a real retry), not return
    // the dead cached promise.
    const p2 = window.LazyLoader.maxgraph();
    scripts = document.head.querySelectorAll('script');
    expect(scripts.length).toBe(2);

    window.maxgraph = {};
    scripts[1].onload();
    await expect(p2).resolves.toBeUndefined();
  });

  it('loads code from this server only: a failed load tries nowhere else', async () => {
    loadLazyLoader();
    delete window.ABCJS;
    const loading = window.LazyLoader.abcjs();
    document.head.querySelector('script').onerror();

    await expect(loading).rejects.toThrow(/Failed to load abcjs/);
    const sources = [...document.head.querySelectorAll('script')].map((script) => script.getAttribute('src'));
    expect(sources).toEqual(['vendor/js/abcjs-basic-min.min.js']);
  });
});

describe('the page', () => {
  const read = (file) => fs.readFileSync(path.join(__dirname, '../../docker/services/ruby', file), 'utf8');

  it('takes its scripts and styles from this server, with nowhere else to turn when one fails', () => {
    const page = read('views/index.erb');
    const tags = page.match(/<(script|link)\b[^>]*>/g) || [];

    expect(tags.length).toBeGreaterThan(20);
    tags.forEach((tag) => {
      expect(tag).not.toMatch(/\b(src|href)\s*=\s*["']?(https?:)?\/\//i);
      expect(tag).not.toMatch(/\bonerror\s*=/i);
    });
    expect(read('public/js/monadic/lazy-loader.js')).not.toMatch(/https?:\/\//);
  });
});
