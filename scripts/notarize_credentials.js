'use strict';

// Notarization credentials for scripts/notarize.js (.app, afterSign) and
// scripts/notarize-dmg.js (DMG, afterAllArtifactBuild).
//
// Only a release build (`rake build`, which sets MONADIC_RELEASE_BUILD=1) is
// notarized: any other build sends nothing to Apple, whatever is set.
//
// NOTARY_PROFILE names a profile saved once with
// `xcrun notarytool store-credentials <name>`. notarytool reads the password
// from the keychain, so it never appears in this process, its environment or
// a command line. A release build stops without it.

function isReleaseBuild(env = process.env) {
  return env.MONADIC_RELEASE_BUILD === '1';
}

// Options for @electron/notarize, or null after a warning when this is not a
// release build; throws in a release build without a profile.
function credentialsOrSkip(label, env = process.env, warn = console.warn) {
  if (!isReleaseBuild(env)) {
    warn(`[${label}] skipping notarization (not a release build).`);
    return null;
  }
  if (!env.NOTARY_PROFILE) {
    throw new Error(`[${label}] release build stopped: NOTARY_PROFILE is not set (xcrun notarytool store-credentials).`);
  }
  return { keychainProfile: env.NOTARY_PROFILE };
}

module.exports = { isReleaseBuild, credentialsOrSkip };
