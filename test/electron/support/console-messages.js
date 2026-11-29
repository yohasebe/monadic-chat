// The messages monadic.sh names for the console (console.NAME), read from
// the script: { NAME: { text, values } }, the English as a template with
// {{VALUE}} where the script puts a variable it carries as data-p-VALUE.
const fs = require('fs');
const path = require('path');

const SCRIPT = fs.readFileSync(path.join(__dirname, '..', '..', '..', 'docker', 'monadic.sh'), 'utf8');
const NAMED = /<(p|li) data-i18n-key='console\.(\w+)'((?: data-p-\w+='[^']*')*)>(?:<i [^>]*><\/i>\s*)?([\s\S]*?)<\/\1>/g;
const CARRIED = / data-p-(\w+)='\$\(attr_text "\$\{(\w+)\}"\)'/g;

function consoleMessages() {
  const messages = {};
  for (const [, , name, attrs, english] of SCRIPT.matchAll(NAMED)) {
    let text = english;
    const values = [];
    for (const [, value, variable] of attrs.matchAll(CARRIED)) {
      values.push(value);
      text = text.split(`\${${variable}}`).join(`{{${value}}}`).split(`$${variable}`).join(`{{${value}}}`);
    }
    if (messages[name] && messages[name].text !== text) {
      throw new Error(`console.${name} has two texts in monadic.sh`);
    }
    messages[name] = { text, values: values.sort() };
  }
  return messages;
}

module.exports = { SCRIPT, consoleMessages };
