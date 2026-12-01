const deadline = Date.now() + 120_000;
const timer = setInterval(() => {
  const dialogs = Array.from(document.querySelectorAll('[role="dialog"]'));
  for (const dialog of dialogs) {
    const heading = dialog.querySelector('h2');
    if (heading?.textContent.trim() !== 'Terminal command') continue;
    const install = Array.from(dialog.querySelectorAll('button')).find((button) =>
      !button.disabled && button.textContent.trim() === 'Install cockpit-cli');
    if (install) {
      clearInterval(timer);
      install.click();
      return;
    }
  }
  if (Date.now() >= deadline) clearInterval(timer);
}, 250);
