// The containers' clock follows the user's time zone: monadic.sh settles on
// one name for every subcommand and the compose files hand it to the
// containers. Run against a stand-in docker CLI that notes what it was given.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const DOCKER = path.join(__dirname, '../../docker');
const SCRIPT = path.join(DOCKER, 'monadic.sh');
const FUNCTIONS = fs.readFileSync(SCRIPT, 'utf8').match(/^zone_known\(\) \{[\s\S]*?^zone_of_link\(\) \{[\s\S]*?^\}/m)[0];

let dir;
beforeAll(() => {
  dir = fs.mkdtempSync(path.join(os.tmpdir(), 'container-clock-'));
  fs.mkdirSync(path.join(dir, 'bin'));
  fs.writeFileSync(path.join(dir, 'bin', 'docker'), '#!/bin/bash\necho "$MONADIC_TZ" > "$HOME/zone"\n', { mode: 0o755 });
});
afterAll(() => fs.rmSync(dir, { recursive: true, force: true }));

function zoneGiven(env) {
  fs.rmSync(path.join(dir, 'zone'), { force: true });
  spawnSync('bash', [SCRIPT, 'runtime'], {
    env: { HOME: dir, PATH: `${path.join(dir, 'bin')}:/usr/bin:/bin`, ...env }, encoding: 'utf8', timeout: 20000
  });
  return fs.readFileSync(path.join(dir, 'zone'), 'utf8').trim();
}

function zoneOfLink(target) {
  const link = path.join(dir, 'localtime');
  fs.rmSync(link, { force: true });
  fs.symlinkSync(target, link);
  return spawnSync('bash', ['-c', `${FUNCTIONS}\nzone_of_link "$1"`, '_', link], { encoding: 'utf8' }).stdout.trim();
}

describe("the time zone monadic.sh gives the containers", () => {
  test("is the app's, before the shell's", () => {
    expect(zoneGiven({ MONADIC_TZ: 'America/Argentina/Buenos_Aires', TZ: 'Asia/Tokyo' })).toBe('America/Argentina/Buenos_Aires');
    expect(zoneGiven({ TZ: ':Asia/Tokyo' })).toBe('Asia/Tokyo');
    expect(zoneGiven({ MONADIC_TZ: 'Asia/Calcutta' })).toBe('Asia/Calcutta');
  });

  test('is never a name that is not a zone, nor empty', () => {
    const bad = ['', '+09:00', 'asia/tokyo-x', 'Foo/Bar', '/etc/passwd', 'JST-9', '../UTC', 'Asia/../UTC', 'Asia/', 'Asia', 'Asia/Tokyo\nX', `A${'a'.repeat(64)}`];
    for (const name of bad) expect(zoneGiven({ MONADIC_TZ: name, TZ: 'Pacific/Auckland' })).toBe('Pacific/Auckland');
  });

  test("is read from the computer's own setting otherwise", () => {
    expect(zoneOfLink('/var/db/timezone/zoneinfo/America/Argentina/Buenos_Aires')).toBe('America/Argentina/Buenos_Aires');
    expect(zoneOfLink('../usr/share/zoneinfo/posix/Asia/Tokyo')).toBe('Asia/Tokyo');
    expect(zoneOfLink('/usr/share/zoneinfo/right/UTC')).toBe('UTC');
    expect(zoneOfLink('/somewhere/else')).toBe('');
    expect(zoneGiven({})).not.toBe('');
  });

  test('reaches the containers that show or tell a time', () => {
    for (const service of ['ruby', 'python', 'selenium']) {
      expect(fs.readFileSync(path.join(DOCKER, `services/${service}/compose.yml`), 'utf8')).toMatch(/^\s+(- TZ=|TZ: )\$\{MONADIC_TZ:-UTC\}$/m);
    }
  });
});
