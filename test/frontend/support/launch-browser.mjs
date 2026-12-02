// The browser the *-browser.mjs drivers measure in: chrome-headless-shell,
// which puppeteer installs beside Chrome for Testing and which opens no
// window or Dock icon.
import puppeteer from 'puppeteer';

export function launchBrowser(args = []) {
  return puppeteer.launch({ headless: 'shell', args: ['--no-sandbox', ...args] });
}
