// The Library is in a Docker volume. Rebuilding removes containers and
// images only; the volume goes with the uninstall, which asks first.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync, spawnSync } = require('child_process');

const MONADIC_SH = path.join(__dirname, '../../docker/monadic.sh');
const LINES = fs.readFileSync(MONADIC_SH, 'utf8').split('\n').filter((line) => !/^\s*#/.test(line));
const VOLUME = 'monadic-chat-qdrant-data';

const fn = (name) => execFileSync('sed', ['-n', `/^${name}() {/,/^}/p`, MONADIC_SH], { encoding: 'utf8' });

// Runs one function of monadic.sh with docker replaced by a stub that has
// the volume and records what it is asked; the recorded calls.
function dockerCalls(name, more = []) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'library-volume-'));
  try {
    const log = path.join(dir, 'calls');
    const script = [
      'docker_stub() {',
      `  echo "$*" >> "${log}"`,
      `  [ "$1 $2" = "volume ls" ] && echo "local     ${VOLUME}"`,
      '  return 0',
      '}',
      'DOCKER=docker_stub',
      'set_docker_compose() { :; }; remove_project_dangling_images() { :; }',
      fn('image_refs'), fn('remove_container'), fn('remove_volume'), fn('remove_data_volumes'), fn('remove_containers'),
      ...more,
      name,
    ].join('\n');
    const run = spawnSync('bash', ['-c', script], { env: { PATH: process.env.PATH, HOME: dir }, encoding: 'utf8' });
    expect(run.stderr).toBe('');
    return fs.readFileSync(log, 'utf8').trim().split('\n');
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

describe('the volume of the Library', () => {
  test('is kept when the containers are removed for a rebuild', () => {
    const calls = dockerCalls('remove_containers');
    expect(calls.some((call) => / down /.test(call))).toBe(true);
    expect(calls.filter((call) => /^volume rm|--volumes| -v\b/.test(call))).toEqual([]);
  });

  test('is removed with the data', () => {
    expect(dockerCalls('remove_data_volumes')).toContain(`volume rm ${VOLUME}`);
  });

  test('is removed by the uninstall although an old image could not be', () => {
    const calls = dockerCalls('remove_containers && remove_data_volumes', ['remove_project_dangling_images() { return 1; }']);
    expect(calls).toContain(`volume rm ${VOLUME}`);
  });

  test('is removed by the uninstall alone', () => {
    const text = LINES.join('\n');
    expect(text.match(/\bvolume rm\b/g)).toHaveLength(1);
    expect(fn('remove_volume')).toMatch(/\bvolume rm\b/);
    const callers = (name, inside) => LINES.filter((line) => new RegExp(`\\b${name}\\b(?!\\()`).test(line)).length
      - fn(inside).split('\n').filter((line) => new RegExp(`^\\s*${name}\\b(?!\\()`).test(line)).length;
    expect(callers('remove_volume', 'remove_data_volumes')).toBe(0);
    expect(LINES.filter((line) => /\bremove_data_volumes\b(?!\()/.test(line))).toHaveLength(1);
    expect(text.match(/^remove\)\n([\s\S]*?);;/m)[1]).toMatch(/\bremove_data_volumes\b/);
  });
});
