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

// What settle_zone makes of a name on a computer whose list has only these.
function settledWhere(known, name) {
  const list = fs.mkdtempSync(path.join(dir, 'zoneinfo-'));
  for (const zone of known) {
    fs.mkdirSync(path.join(list, path.dirname(zone)), { recursive: true });
    fs.writeFileSync(path.join(list, zone), '');
  }
  return spawnSync('bash', ['-c', `${FUNCTIONS}\n_zoneinfo="$1"\nsettle_zone "$2" && echo "$_settled"`, '_', list, name], { encoding: 'utf8' }).stdout.trim();
}

const RENAMED = FUNCTIONS.match(/ZONES_RENAMED="([^"]+)"/)[1].split('\n').map(pair => pair.split('='));

describe("the time zone monadic.sh gives the containers", () => {
  test("is the app's, before the shell's", () => {
    expect(zoneGiven({ MONADIC_TZ: 'America/Argentina/Buenos_Aires', TZ: 'Asia/Tokyo' })).toBe('America/Argentina/Buenos_Aires');
    expect(zoneGiven({ TZ: ':Asia/Tokyo' })).toBe('Asia/Tokyo');
  });

  test('has its present name', () => {
    expect(zoneGiven({ MONADIC_TZ: 'Asia/Calcutta' })).toBe('Asia/Kolkata');
    expect(zoneGiven({ TZ: 'America/Buenos_Aires' })).toBe('America/Argentina/Buenos_Aires');
  });

  test.each(RENAMED)('is known by either name, %s or %s, and told by the present one', (former, present) => {
    for (const known of [former, present]) {
      for (const name of [former, present]) expect(settledWhere([known], name)).toBe(present);
    }
    expect(settledWhere(['Asia/Tokyo'], former)).toBe('');
  });

  test('is never a name that is not a zone, nor empty', () => {
    const bad = ['', '+09:00', 'asia/tokyo-x', 'Foo/Bar', '/etc/passwd', 'JST-9', '../UTC', 'Asia/../UTC', 'Asia/', 'Asia', 'Asia/Tokyo\nX', 'Asia/Tokyo\n', 'Asia/Calcutta\n', `A${'a'.repeat(64)}`];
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
