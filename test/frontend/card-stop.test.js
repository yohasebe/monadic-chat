/**
 * @jest-environment jsdom
 */

// The Stop button of a card ends the reading of the reply that is being
// written, too: the rest of it is not read when it comes.

test('the Stop of a card stops the reading here and on the server', () => {
  document.body.innerHTML = '<div id="monadic-spinner"><span></span></div>' +
    '<div class="card" id="m1"><button class="func-stop"></button></div>';
  window.$id = global.$id = (id) => document.getElementById(id);
  window.$hide = global.$hide = jest.fn();
  global.ttsStop = jest.fn();
  global.getTranslation = (_key, words) => words;
  window.safeWsSend = jest.fn();
  window.BackgroundReply = { stopSpeech: jest.fn() };

  const { attachEventListeners } = require('../../docker/services/ruby/public/js/monadic/cards');
  const card = document.getElementById('m1');
  attachEventListeners(card);
  card.querySelector('.func-stop').click();

  expect(global.ttsStop).toHaveBeenCalled();
  expect(window.safeWsSend).toHaveBeenCalledWith({ message: 'STOP_TTS' }, { silentDrop: true });
  expect(window.BackgroundReply.stopSpeech).toHaveBeenCalledTimes(1);
});
