'use strict';

// Hands the Ruby container what it needs from this app, once per start of
// that container: the secret every request to the server must carry (the
// server does not start without it), then the 1Password values, if any.
//
// run(subcommand, input) runs a monadic.sh subcommand with input on stdin
// and resolves to { code, stdout }. startedAtFrom reads a start time from
// such a result. prepare() reads the 1Password values before a start that
// has had nothing from this app is served, so that both arrive together.
// warn(key) shows a message to the user; log(text) notes a failure without
// any value.
//
// deliverIfNeeded() resolves to { status, startedAt }:
//   done    - the start at startedAt has all it needs, from this call or an
//             earlier one
//   retry   - nothing is running yet, or something failed; ask again
//   stopped - the container cannot be served and was stopped

function createSecretDelivery({ run, startedAtFrom, appSecret, secretCache, prepare = async () => {}, warn, log = console.error }) {
  let inFlight = false;
  let appSecretDeliveredFor = null;
  let preparedFor = null;

  const RETRY = { status: 'retry', startedAt: null };

  async function deliverIfNeeded() {
    if (inFlight) return RETRY;
    inFlight = true;
    try {
      let startedAt = startedAtFrom(await run('ruby-started-at', ''));
      if (!startedAt) return RETRY;
      if (startedAt !== appSecretDeliveredFor) {
        if (startedAt !== preparedFor) {
          await prepare();
          preparedFor = startedAt;
        }
        // monadic.sh starts a container that holds another run's secret
        // again, so the start the secret went to is the one it reports.
        const handed = await run('deliver-app-secret', appSecret.current());
        if (handed.code === 3) {
          // The Ruby container was built before the server checked its
          // requests: monadic.sh stopped it, so nothing answers and no
          // window opens.
          warn('messages.requestCheckStaleContainer');
          return { status: 'stopped', startedAt: null };
        }
        startedAt = handed.code === 0 ? startedAtFrom(handed) : null;
        if (!startedAt) {
          log('Could not hand the app secret to the Ruby container');
          return RETRY;
        }
        appSecretDeliveredFor = startedAt;
        preparedFor = startedAt;
      }
      // With references, the container waits to be told what they gave,
      // even when none could be read: it is handed that too.
      if (!secretCache.hasReferences() || startedAt === secretCache.deliveredFor) return { status: 'done', startedAt };
      const { code } = await run('deliver-secrets', secretCache.payload());
      if (code === 3) {
        // The Ruby container was built before this app could read 1Password
        // references, so it would send the op:// text to providers as keys.
        // Say so once per start of that container, and keep the values here.
        secretCache.deliveredFor = startedAt;
        warn('messages.opReferencesStaleContainer');
        return { status: 'done', startedAt };
      }
      if (code !== 0) {
        log('Could not hand the 1Password values to the Ruby container');
        return RETRY;
      }
      // The values went to the start that is running now, or to none.
      if (startedAtFrom(await run('ruby-started-at', '')) !== startedAt) return RETRY;
      secretCache.deliveredFor = startedAt;
      return { status: 'done', startedAt };
    } catch (_) {
      log('Could not reach the Ruby container to hand it the app secret');
      return RETRY;
    } finally {
      inFlight = false;
    }
  }

  return { deliverIfNeeded };
}

// One reading of the 1Password values at a time. always() reads, or joins
// the reading under way; once() reads only when none has finished yet, so a
// start the app finds by itself does not ask 1Password again for what a
// Start has just read.
function sharePreparation(read) {
  let underWay = null;
  let finished = false;
  const always = () => {
    if (!underWay) {
      underWay = Promise.resolve().then(read).then(() => { finished = true; }).finally(() => { underWay = null; });
    }
    return underWay;
  };
  const once = () => underWay || (finished ? Promise.resolve() : always());
  return { always, once };
}

module.exports = { createSecretDelivery, sharePreparation };
