// Calls the functions of app_hand.js on a page, in a world of their own, as
// app_hand.rb does. stdin: [{ html, calls: [[name, ...arguments], ...] }, ...],
// in which ['page', code] runs code as the page's own; stdout: the answers
// of each.
import { readFileSync } from 'node:fs';
import { launchBrowser } from './launch-browser.mjs';

let input = '';
for await (const chunk of process.stdin.setEncoding('utf8')) input += chunk;
const script = readFileSync(new URL('../../../docker/services/ruby/lib/monadic/work_screen/app_hand.js', import.meta.url), 'utf8');
const browser = await launchBrowser();

async function answersOf({ html, calls }) {
  const page = await browser.newPage();
  await page.setViewport({ width: 800, height: 600 });
  await page.setContent(html);
  const cdp = await page.createCDPSession();
  const { frameTree } = await cdp.send('Page.getFrameTree');
  const { executionContextId } = await cdp.send('Page.createIsolatedWorld', { frameId: frameTree.frame.id });
  const { result } = await cdp.send('Runtime.evaluate', { expression: script, contextId: executionContextId });
  const answers = [];
  for (const [name, ...given] of calls) {
    if (name === 'page') {
      answers.push(await page.evaluate(given[0]));
      continue;
    }
    const said = await cdp.send('Runtime.callFunctionOn', {
      objectId: result.objectId, functionDeclaration: 'function (name, ...given) { return this[name](...given); }',
      arguments: [name, ...given].map((value) => ({ value })), returnByValue: true
    });
    if (said.exceptionDetails) throw new Error(JSON.stringify(said.exceptionDetails));
    answers.push(said.result.value === undefined ? null : said.result.value);
  }
  await page.close();
  return answers;
}

try {
  const all = [];
  for (const asked of JSON.parse(input)) all.push(await answersOf(asked));
  process.stdout.write(JSON.stringify(all));
} finally {
  await browser.close();
}
