const path = require('path');
const { spawnSync } = require('child_process');

// What the AI is told a control is called is what the interface calls it now.
test('the names given with the manual are those of the translations (npm run build:names)', () => {
  const script = path.join(__dirname, '../../scripts/build_interface_names.mjs');
  const run = spawnSync(process.execPath, [script, '--verify'], { encoding: 'utf8' });
  expect(run.stderr).toBe('');
  expect(run.status).toBe(0);
});
