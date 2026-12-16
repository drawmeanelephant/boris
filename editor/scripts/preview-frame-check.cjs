// Real-host browser gate for the embedded Boris preview frame.
// Proves the iframe actually renders through the host's Content-Security-Policy
// and that a Boris rebuild round-trips end to end in a real browser.
//
// Usage: node preview-frame-check.cjs APP_URL EXPECTED_FRAGMENT
//
// Requires playwright and its chromium browser, e.g. from editor/ui/node_modules:
//   NODE_PATH=editor/ui/node_modules node editor/scripts/preview-frame-check.cjs ...
'use strict';

const { chromium } = require('playwright');

(async () => {
  const [appUrl, expectedFragment] = process.argv.slice(2);
  if (!appUrl || !expectedFragment) throw new Error('usage: preview-frame-check.cjs APP_URL EXPECTED_FRAGMENT');
  const browser = await chromium.launch();
  const context = await browser.newContext();
  const page = await context.newPage();
  const violations = [];
  page.on('console', (msg) => {
    if (/Refused to frame|Content Security Policy/i.test(msg.text())) violations.push(msg.text());
  });
  try {
    await page.goto(appUrl, { waitUntil: 'domcontentloaded' });
    // The Preview pane lives in Review density (#990); a cold open is the
    // calm Author view. Switch modes the way an author would, then rebuild.
    await page.getByRole('group', { name: 'Editor density' })
      .getByRole('button', { name: 'Review', exact: true })
      .click();
    await page.locator('#preview').waitFor({ timeout: 30000 });
    await page.getByRole('button', { name: 'Rebuild preview' }).click();
    await page.locator('p.preview-state').filter({ hasText: 'success' }).waitFor({ timeout: 120000 });
    const frameBody = page.frameLocator('iframe[title="Boris site preview"]').locator('body');
    await frameBody.waitFor({ timeout: 30000 });
    const text = await frameBody.innerText();
    if (!text.includes(expectedFragment)) {
      throw new Error(`preview frame did not render committed dist bytes (expected "${expectedFragment}")`);
    }
    await page.getByRole('button', { name: 'content/notes/trip.md', exact: true }).click();
    await page.getByRole('textbox', { name: 'Source for content/notes/trip.md' }).waitFor();
    await page.getByRole('button', { name: 'Preview this page' }).press('Enter');
    await frameBody.locator('h1').filter({ hasText: 'Kyoto' }).waitFor({ timeout: 5000 });
    await frameBody.getByRole('link', { name: 'Home', exact: true }).first().click();
    await frameBody.filter({ hasText: expectedFragment }).waitFor();

    // A different tab can replace the route while this tab browses the site.
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    const other = await context.newPage();
    await other.goto(appUrl);
    await other.getByRole('button', { name: 'content/notes/trip.md', exact: true }).click();
    await other.getByRole('textbox', { name: 'Source for content/notes/trip.md' })
      .fill('---\nid: travel/{city}\ntitle: Moved\n---\n\n# Moved\n');
    const rebuilt = other.waitForResponse('**/api/preview/rebuild');
    await other.getByRole('button', { name: 'Save file', exact: true }).click();
    if ((await (await rebuilt).json()).phase !== 'success') throw new Error('second tab failed to rebuild');
    await other.close();
    await page.getByRole('button', { name: 'content/notes/trip.md', exact: true }).click();
    await page.getByRole('textbox', { name: 'Source for content/notes/trip.md' }).waitFor();
    await page.getByRole('button', { name: 'Preview this page' }).press('Enter');
    await frameBody.locator('h1').filter({ hasText: 'Moved' }).waitFor({ timeout: 5000 });
    if (violations.length > 0) throw new Error('CSP violations while framing preview: ' + violations.join(' | '));
    console.log(`preview frame renders committed dist bytes (${expectedFragment})`);
  } finally {
    await browser.close();
  }
})().catch((err) => {
  console.error('preview-frame-check: ' + err.message);
  process.exit(1);
});