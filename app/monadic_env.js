'use strict';

// The settings from ~/monadic/config/env that monadic.sh and the compose
// files read from their environment. Only these are passed to monadic.sh.
//
// Passing the whole file used to put every API key into the environment of
// monadic.sh, docker and docker compose, visible to other processes of the
// same user, although none of them reads a key (the Ruby server reads them
// from the file itself). test/electron/monadic-env.test.js compares this list
// with the variables the scripts actually read.
const MONADIC_SH_ENV = Object.freeze([
  // Install options (PY_OPTIONS in monadic.sh, build args in compose)
  'INSTALL_LATEX', 'PYOPT_NLTK', 'PYOPT_SPACY', 'PYOPT_GENSIM', 'PYOPT_LIBROSA',
  'PYOPT_MEDIAPIPE', 'PYOPT_TRANSFORMERS', 'PYOPT_PLOTLY_STATIC', 'PYOPT_JUPYTERLAB', 'IMGOPT_IMAGEMAGICK',
  // Optional services and their runtime settings
  'PRIVACY_FILTER', 'PRIVACY_LANGS', 'PRIVACY_DEV_PORT',
  'EXTRACTOR_SERVICE', 'EXTRACTOR_LANGS', 'EXTRACTOR_OCR', 'EXTRACTOR_DEV_PORT',
  // Networking, logging, images and build switches
  'EXTRA_LOGGING', 'MONADIC_IMAGE_TAG', 'MONADIC_DEV',
  'AUTO_REFRESH_RUBY_ON_HEALTH_FAIL', 'FORCE_RUBY_REBUILD_NO_CACHE', 'STALE_LOCK_MAX_SECS'
]);

// The part of a parsed env file that monadic.sh may see.
function monadicShEnv(envConfig) {
  const env = {};
  for (const key of MONADIC_SH_ENV) {
    if (envConfig && envConfig[key] !== undefined) env[key] = envConfig[key];
  }
  return env;
}

function zoneOfThisComputer() {
  return Intl.DateTimeFormat().resolvedOptions().timeZone;
}

// What tells monadic.sh this computer's time zone, for the containers' clock.
// Asked at each start, as the computer may have moved. monadic.sh checks the
// name, and finds one itself when it is empty. On Windows a variable reaches
// WSL only when WSLENV names it.
function clockEnv({ env = process.env, platform = process.platform, detect = zoneOfThisComputer } = {}) {
  let zone = '';
  try {
    zone = detect() || '';
  } catch { /* left to monadic.sh */ }
  if (platform !== 'win32') return { MONADIC_TZ: zone };
  const passed = (env.WSLENV || '').split(':').filter(entry => entry && entry.split('/')[0] !== 'MONADIC_TZ');
  return { MONADIC_TZ: zone, WSLENV: [...passed, 'MONADIC_TZ/u'].join(':') };
}

// The program and arguments that run a monadic.sh subcommand without a shell,
// for calls whose input is secret: nothing is interpreted, and nothing but the
// subcommand names reaches a command line. On Windows the script runs inside
// WSL with --exec: a plain `wsl <command>` joins its arguments and hands them
// to the Linux user's default shell, which would split a path with spaces.
function monadicInvocation(scriptPath, args, { platform = process.platform, toUnixPath } = {}) {
  if (platform === 'win32') return { cmd: 'wsl', argv: ['--exec', toUnixPath(scriptPath), ...args] };
  return { cmd: scriptPath, argv: [...args] };
}

module.exports = { MONADIC_SH_ENV, monadicShEnv, clockEnv, monadicInvocation };
