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
      `  [ "$1 $2" = "volume ls" ] && echo "${VOLUME}"`,
      '  return 0',
      '}',
      'DOCKER=docker_stub',
      LINES.find((line) => line.startsWith('DATA_VOLUMES=')),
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

  // The uninstall itself, to its exit status, with a docker that has one of
  // each in files named kind:name.
  const TEXT = fs.readFileSync(MONADIC_SH, 'utf8');
  const ONE_OF_EACH = ['container:monadic-chat-ruby-container', `volume:${VOLUME}`, 'image:yohasebe-monadic-chat', 'image:ghcr.io-monadic-python'];
  const uninstall = (fails) => {
    const script = `
      docker_stub() {
        ${fails}
        cd "$HOME"
        case "$1 $2" in
          "volume ls") ls | sed -n 's/^volume://p' ;;
          "volume rm") rm -f "volume:$3" ;;
          "ps -a"|"container ls") ls | sed -n 's/^container://p' ;;
          "rm "*|"container rm") rm -f container:* ;;
          "images "*) [ ! -e image:yohasebe-monadic-chat ] || echo yohasebe/monadic-chat:latest; [ ! -e image:ghcr.io-monadic-python ] || echo ghcr.io/yohasebe/monadic-python:latest ;;
          "rmi -f") case "$3" in *python*) rm -f image:ghcr.io* ;; *) rm -f image:yohasebe* ;; esac ;;
        esac
      }
      DOCKER=docker_stub; DATA_VOLUMES=${TEXT.match(/^DATA_VOLUMES=(.*)$/m)[1]}
      set_docker_compose() { :; }; remove_project_dangling_images() { :; }; library_lock() { :; }; library_copy_idle() { :; }
      ${['image_refs', 'remove_image', 'remove_container', 'remove_volume', 'remove_data_volumes', 'service_image_names', 'remove_service_images', 'nothing_left', 'remove_containers'].map(fn).join('\n')}
      ${TEXT.match(/^remove\)\n([\s\S]*?)^ {2};;/m)[1]}
      exit 0`;
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'library-uninstall-'));
    try {
      ONE_OF_EACH.forEach((one) => fs.writeFileSync(path.join(dir, one), ''));
      const run = spawnSync('bash', ['-c', script], { env: { PATH: process.env.PATH, HOME: dir }, encoding: 'utf8' });
      return { status: run.status, said: run.stdout.match(/console\.remove\w+/g), left: fs.readdirSync(dir) };
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  };

  test('the uninstall leaves nothing, and says so', () => {
    expect(uninstall('')).toEqual({ status: 0, said: ['console.removed'], left: [] });
  });

  test.each([
    ['container', '"rm "*|"container rm "*', ONE_OF_EACH[0]],
    ['Library', '"volume rm "*', ONE_OF_EACH[1]],
    ["app's own image", '"rmi -f yohasebe"*', ONE_OF_EACH[2]],
    ["service's image", '"rmi -f ghcr"*', ONE_OF_EACH[3]]
  ])('an uninstall that cannot remove the %s removes the rest, and does not say it is done', (_name, asked, left) => {
    expect(uninstall(`case "$*" in ${asked}) return 1 ;; esac`)).toEqual({ status: 1, said: ['console.removeFailed'], left: [left] });
  });

  test.each(['"volume ls"*', 'images*', '"images --format"*', '"ps -a"*'])('an uninstall is not said to be done when docker does not answer %s', (asked) => {
    expect(uninstall(`case "$*" in ${asked}) return 1 ;; esac`)).toMatchObject({ status: 1, said: ['console.removeFailed'] });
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
