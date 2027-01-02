const fs = require('fs');
const path = require('path');
const { onUnlessFalse } = require('../../app/setting_values');

describe('a setting that is off unless turned on', () => {
  it('is on for "true" only, and the settings window reads the past chats that way', () => {
    const { offUnlessTrue } = require('../../app/setting_values.js');
    expect(['true', ' TRUE ', true].map(offUnlessTrue)).toEqual([true, true, true]);
    expect([undefined, null, '', 'false', 'yes'].map(offUnlessTrue)).toEqual([false, false, false, false, false]);
    const html = ['settings.html', 'settings-page.js'].map((file) => fs.readFileSync(path.join(__dirname, '../../app', file), 'utf8')).join('\n');
    expect(html).toContain("document.getElementById('history-in-chats').checked = window.settingValues.offUnlessTrue(data.HISTORY_IN_CHATS);");
    expect(html).toContain("HISTORY_IN_CHATS: document.getElementById('history-in-chats').checked");
  });
});

describe('a setting that is on unless turned off', () => {
  it('is on when unset or anything but "false", and off for "false" in any case or spacing', () => {
    expect([undefined, null, '', 'true', 'yes', 'TRUE'].map(onUnlessFalse)).toEqual([true, true, true, true, true, true]);
    expect(['false', 'False', ' FALSE ', 'false\n'].map(onUnlessFalse)).toEqual([false, false, false, false]);
  });

  it('is shown and saved by the settings window through the same reading', () => {
    const html = ['settings.html', 'settings-page.js'].map((file) => fs.readFileSync(path.join(__dirname, '../../app', file), 'utf8')).join('\n');
    expect(html).toContain('<script src="./setting_values.js"></script>');
    for (const [key, id] of [['LIBRARY_IN_CHATS', 'library-in-chats'], ['WEB_SEARCH_IN_CHATS', 'web-search-in-chats'], ['WIKIPEDIA_IN_CHATS', 'wikipedia-in-chats'], ['SECOND_OPINION_IN_CHATS', 'second-opinion-in-chats'], ['BACKGROUND_REPLY_NOTIFICATIONS', 'background-reply-notifications']]) {
      expect(html).toContain(`document.getElementById('${id}').checked = window.settingValues.onUnlessFalse(data.${key});`);
      expect(html).toMatch(new RegExp(`${key}: document\\.getElementById\\('${id}'\\)\\.checked`));
    }
  });
});
