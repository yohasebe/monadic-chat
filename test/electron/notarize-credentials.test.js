// A release build (MONADIC_RELEASE_BUILD=1, set by `rake build`) is notarized
// with a keychain profile or stops; any other build sends nothing to Apple.
const { isReleaseBuild, credentialsOrSkip } = require('../../scripts/notarize_credentials');

const PASSWORD = 'fake-app-specific-password-1234';
const ACCOUNT = { APPLEID: 'dev@example.com', APPLEIDPASS: PASSWORD, TEAMID: 'TEAM123456' };

describe('notarization credentials', () => {
  test('only MONADIC_RELEASE_BUILD=1 marks a release build', () => {
    expect(isReleaseBuild({ MONADIC_RELEASE_BUILD: '1' })).toBe(true);
    expect(isReleaseBuild({})).toBe(false);
    expect(isReleaseBuild({ MONADIC_RELEASE_BUILD: 'true' })).toBe(false);
  });

  test('a release build uses the keychain profile, so no password passes through this process', () => {
    expect(credentialsOrSkip('notarize', { MONADIC_RELEASE_BUILD: '1', NOTARY_PROFILE: 'p', ...ACCOUNT }, jest.fn()))
      .toEqual({ keychainProfile: 'p' });
  });

  test('a release build without a profile stops, and names no value', () => {
    let message = '';
    try {
      credentialsOrSkip('notarize', { MONADIC_RELEASE_BUILD: '1', ...ACCOUNT }, jest.fn());
    } catch (e) { message = e.message; }
    expect(message).toMatch(/release build stopped.*NOTARY_PROFILE/);
    Object.values(ACCOUNT).forEach(value => expect(message).not.toContain(value));
  });

  test('any other build warns and skips, whatever credentials are set', () => {
    const warn = jest.fn();
    expect(credentialsOrSkip('notarize-dmg', { NOTARY_PROFILE: 'p', ...ACCOUNT }, warn)).toBeNull();
    expect(warn).toHaveBeenCalledWith(expect.stringContaining('skipping notarization'));
  });
});
