const fs = require('node:fs');
const path = require('node:path');

const appRoot = process.cwd();
fs.copyFileSync(path.join(__dirname, 'mac-ui-driver.js'), path.join(appRoot, 'src/installer-smoke.js'));
const page = path.join(appRoot, 'index.html');
const html = fs.readFileSync(page, 'utf8')
  .replace('<head>', '<head><script>localStorage.setItem("agtools.active_page", "codebuddy-cn");</script>')
  .replace('</body>', '<script type="module" src="/src/installer-smoke.js"></script></body>');
fs.writeFileSync(page, html);
