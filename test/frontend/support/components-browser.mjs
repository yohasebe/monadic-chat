// Reads the components of a page with components.js, as components.rb runs
// it. stdin: { html, limits }; stdout: { result, inner }.
import { readFileSync } from 'node:fs';
import { launchBrowser } from './launch-browser.mjs';

let input = '';
for await (const chunk of process.stdin.setEncoding('utf8')) input += chunk;
const { html, limits } = JSON.parse(input);
const script = readFileSync(new URL('../../../docker/services/ruby/lib/monadic/work_screen/components.js', import.meta.url), 'utf8');
const browser = await launchBrowser();
try {
  const page = await browser.newPage();
  await page.setViewport({ width: 800, height: 600 });
  await page.setContent(html);
  process.stdout.write(JSON.stringify(await page.evaluate(`${script.trim()}(${JSON.stringify(limits)})`)));
} finally {
  await browser.close();
}
