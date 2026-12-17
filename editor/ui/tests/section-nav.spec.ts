import { expect, test, type Page } from '@playwright/test';

// Section nav feedback e2e (#941): arrival highlight, scrollspy
// aria-current, sticky reachability, focus hand-off, and the mobile edge
// affordance. Same mocked-host approach as the other suites: every endpoint
// is routed in-page, no Zig host is spawned. Sticky positioning itself is a
// browser layout behavior; the e2e asserts the functional contract (the nav
// stays visible and operable at any scroll depth and links keep their
// roles/names, which safe-editing.spec.ts pins).

type InstallOptions = {
  /** Launch `open=` param: a cold-launch URL opens this file at connect. */
  open?: string;
  files?: Array<{ path: string }>;
  /** Stored density at load; Review unless a test exercises the cold open. */
  density?: 'author' | 'review';
};

async function installApi(page: Page, options: InstallOptions = {}) {
  await page.route('**/api/health', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({
      status: 'ok', editor_id: 'boris-editor/0.1.0',
      project: { content: true, default_layout: true, publication_profile: true, input_mode: 'markdown' }
    })
  }));
  await page.route('**/api/version', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({ compiler_id: 'boris/2026.12.3' })
  }));
  await page.route('**/api/files', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({
      files: options.files ?? [{ path: 'boris.json' }, { path: 'content/index.md' }],
      last_open: null
    })
  }));
  await page.route('**/api/recovery', route => route.fulfill({
    contentType: 'application/json', body: JSON.stringify({ snapshots: [], skipped: 0 })
  }));
  await page.route('**/api/recovery/snapshot', route => route.fulfill({
    contentType: 'application/json', body: JSON.stringify({ status: 'snapshotted' })
  }));
  await page.route('**/api/recovery/clear', route => route.fulfill({
    contentType: 'application/json', body: JSON.stringify({ status: 'cleared' })
  }));
  await page.route('**/api/files/probe', async route => {
    const body = route.request().postDataJSON() as { fingerprint?: string };
    await route.fulfill({
      contentType: 'application/json',
      body: JSON.stringify({ status: 'unchanged', fingerprint: body.fingerprint ?? 'a'.repeat(64), read_only: false })
    });
  });
  await page.route('**/api/files/open', async route => {
    const { path } = route.request().postDataJSON() as { path: string };
    await route.fulfill({
      contentType: 'application/json',
      body: JSON.stringify({ status: 'opened', path, content: '# Home\n', fingerprint: 'a'.repeat(64), read_only: false })
    });
  });
  await page.route('**/api/files/save', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({ status: 'saved', path: 'content/index.md', content: '# Home\n', fingerprint: 'c'.repeat(64), read_only: false })
  }));
  await page.route('**/api/commands/run', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({
      mode: 'validate', exit_code: 0, failure_class: 'success', compiler_id: 'boris/2026.12.3',
      report_version: null, used_stderr_fallback: false, problems: [], findings: [], impact: []
    })
  }));
  await page.route('**/api/validate-state', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({ supported: false, state: 'idle', cycle: 0, failure_class: null, problems_count: 0 })
  }));
  for (const endpoint of ['state', 'start', 'stop']) {
    await page.route(`**/api/watch/${endpoint}`, route => route.fulfill({
      status: 404, contentType: 'application/json', body: JSON.stringify({ error: 'not_found' })
    }));
  }
  await page.route(/\/api\/watch\/events/, route => route.fulfill({
    status: 404, contentType: 'application/json', body: JSON.stringify({ error: 'not_found' })
  }));
  await page.route('**/api/authoring', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({ frontmatter_schema: { title: 'Boris frontmatter grammar (schema v1)', properties: {} }, completion: null, completion_status: 'build_required' })
  }));
  await page.route('**/api/graph', route => route.fulfill({
    contentType: 'application/json', body: JSON.stringify({ graph: null, graph_status: 'build_required' })
  }));
  await page.route('**/api/publication', route => route.fulfill({
    contentType: 'application/json', body: JSON.stringify({ profiles: [{ path: 'boris.json' }], proof: null })
  }));
  await page.route('**/api/preview/state', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({
      phase: 'idle', generation: 0, exit_code: null, used_stderr_fallback: false,
      message: 'Preview has not been built yet.',
      preview_url: 'https://preview.invalid/?token=test'
    })
  }));
  await page.route('**/api/preview/rebuild', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({
      phase: 'success', generation: 1, exit_code: 0, used_stderr_fallback: false,
      message: 'Preview is current from a successful Boris incremental build.',
      preview_url: 'https://preview.invalid/?token=test'
    })
  }));
  await page.route('https://preview.invalid/**', route => route.fulfill({ contentType: 'text/html', body: '<h1>Compiler output</h1>' }));
  // Launch fragment: token always present; open= exercises the consumed
  // launch-open path (#943).
  const launchParams = new URLSearchParams({ token: 'test-session-token' });
  if (options.open) launchParams.set('open', options.open);
  // Nav currency and layout here assume every pane is mounted, i.e. Review
  // density (#990); the Author/Review switch itself is covered by
  // density-modes.spec.ts.
  await page.addInitScript(mode => localStorage.setItem('boris-editor-density', mode), options.density ?? 'review');
  await page.goto(`/#${launchParams.toString()}`);
}

// The connection readout is a chip (#993): the live region carries the short
// label, and the honest sentence is one activation away. These continuity
// checks are about the sentence, so they expand the chip first.
async function expandConnection(page: Page) {
  // The chip is a sibling of the text-only live region, not a descendant (#993).
  const toggle = page.locator('.connection-chip');
  if ((await toggle.getAttribute('aria-expanded')) !== 'true') await toggle.click();
  return page.locator('.connection-detail');
}

function navLink(page: Page, name: string) {
  return page.getByRole('navigation', { name: 'Editor sections' }).getByRole('link', { name, exact: true });
}

// A jump writes currency to the target synchronously, then animates (smooth
// scroll) and re-asserts viewport truth — per scroll frame and again on the
// component's 600ms fallback timer. An assertion made straight after the
// click therefore samples the pre-scroll instant value, not the settled one.
// Hold until both scroll containers are still and the resync window has
// passed, so the currency assertion reads the verdict the author ends on.
async function waitForJumpToSettle(page: Page) {
  await page.waitForFunction(() => new Promise<boolean>((resolve) => {
    const rail = document.querySelector('.workspace-rail');
    const start = performance.now();
    let lastY = window.scrollY;
    let lastRail = rail ? rail.scrollTop : 0;
    let still = 0;
    const step = () => {
      const y = window.scrollY;
      const r = rail ? rail.scrollTop : 0;
      still = y === lastY && r === lastRail ? still + 1 : 0;
      lastY = y;
      lastRail = r;
      if (still >= 10 && performance.now() - start >= 700) resolve(true);
      else requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  }));
}

test('nav click jumps, focuses the target section, and pulses the arrival highlight', async ({ page }) => {
  await installApi(page);
  await navLink(page, 'Problems').click();
  const problems = page.locator('#problems');
  await expect(problems).toBeFocused();
  await expect(problems).toHaveClass(/arrived/, { timeout: 2_000 });

  // Highlight is transient.
  await expect(problems).not.toHaveClass(/arrived/, { timeout: 3_000 });
  // The URL reflects the section without a native hash navigation, and the
  // launch token rides along (#943).
  const params = new URLSearchParams(new URL(page.url()).hash.slice(1));
  expect(params.get('section')).toBe('problems');
  expect(params.get('token')).toBe('test-session-token');
  // Focus hand-off: the next Tab continues from the landed section.
  await page.keyboard.press('Tab');
  await expect(page.locator('#problems').getByRole('button').first()).toBeFocused();
});

test('rapid nav clicks move the arrival highlight to the newest target', async ({ page }) => {
  await installApi(page);
  await navLink(page, 'Watch').click();
  await expect(page.locator('#watch')).toHaveClass(/arrived/, { timeout: 2_000 });
  await navLink(page, 'Preview').click();
  await expect(page.locator('#preview')).toHaveClass(/arrived/, { timeout: 2_000 });
  await expect(page.locator('#watch')).not.toHaveClass(/arrived/);
});

test('scrollspy keeps aria-current on the section at the reading top', async ({ page }) => {
  await installApi(page);
  const nav = page.getByRole('navigation', { name: 'Editor sections' });
  await expect(nav.locator('a[aria-current="true"]')).toHaveText(/Project|Source/);

  await navLink(page, 'Problems').click();
  await expect(navLink(page, 'Problems')).toHaveAttribute('aria-current', 'true');
  await expect(navLink(page, 'Project')).not.toHaveAttribute('aria-current');

  // Jumping to the last section stays current even where the page clamps:
  // a short document can never park Publication under the nav, so the spy
  // must keep currency on it regardless of geometry. The smooth scroll
  // animates through intermediate sections, so this must poll.
  await navLink(page, 'Publication').click();
  await expect(navLink(page, 'Publication')).toHaveAttribute('aria-current', 'true');

  // Back to the top hands currency back to the leading section. Both scroll
  // containers must reset: at wide viewports the workspace rail scrolls
  // internally, and leaving it offset keeps rail panes pinned at the
  // viewport top in viewport coordinates — where the spy would honestly
  // report them. Polled, because the smooth scroll fires scroll events
  // across several frames.
  await page.evaluate(() => {
    window.scrollTo(0, 0);
    document.querySelector('.workspace-rail')?.scrollTo(0, 0);
  });
  await expect(nav.locator('a[aria-current="true"]')).toHaveAttribute('href', /#(project|source)/);
});

test('scrolling inside the workspace rail moves aria-current with no window scroll', async ({ page }) => {
  await installApi(page);
  // Wide viewport so the rail is its own scroll container (≥80rem rule).
  await page.setViewportSize({ width: 1440, height: 720 });
  const nav = page.getByRole('navigation', { name: 'Editor sections' });

  // Page top, rail untouched: the leading section owns the reading line.
  await expect(navLink(page, 'Project')).toHaveAttribute('aria-current', 'true');

  // Rail-internal scroll alone brings a rail section onto the reading line;
  // the spy must follow with zero window scroll (fails on a window-only
  // listener — #942 review finding 1), then follow back on reset.
  await page.evaluate(() => {
    const rail = document.querySelector('.workspace-rail');
    rail?.scrollTo(0, rail.scrollHeight);
  });
  await expect(nav.locator('a[aria-current="true"]')).toHaveAttribute('href', /#(graph|publication)/);
  await page.evaluate(() => document.querySelector('.workspace-rail')?.scrollTo(0, 0));
  await expect(navLink(page, 'Project')).toHaveAttribute('aria-current', 'true');
  expect(await page.evaluate(() => window.scrollY)).toBe(0);
});

// Graph and Publication are project-level surfaces (#1067): in Review they
// are top-level panes in the workspace rail, after Problems, Preview, and
// Watch, and the nav lists every destination in the order it appears on
// screen. No file is open, so Graph stays a real destination (#970).
for (const width of [1440, 1200]) {
  test(`Review mounts Graph and Publication as rail panes in nav order at ${width}px (#1067)`, async ({ page }) => {
    await page.setViewportSize({ width, height: 900 });
    await installApi(page, { files: [{ path: 'boris.json' }] });
    const rail = page.locator('.workspace-rail');
    await expect(rail.locator(':scope > section')).toHaveCount(5);
    expect(await rail.locator(':scope > section').evaluateAll(sections => sections.map(s => s.id)))
      .toEqual(['problems', 'preview', 'watch', 'graph', 'publication']);
    await expect(page.locator('#source #graph, #source #publication')).toHaveCount(0);

    const nav = page.getByRole('navigation', { name: 'Editor sections' });
    expect(await nav.getByRole('link').evaluateAll(links => links.map(a => a.getAttribute('href'))))
      .toEqual(['#project', '#source', '#problems', '#preview', '#watch', '#graph', '#publication']);
    // Visual order is nav order down the rail, measured in the rail's own
    // content coordinates so its internal scroll cannot reorder anything.
    const tops = await rail.evaluate(el => Array.from(el.children).map(child =>
      child.getBoundingClientRect().top - el.getBoundingClientRect().top + el.scrollTop));
    expect(tops).toEqual([...tops].sort((a, b) => a - b));
    expect(new Set(tops).size).toBe(tops.length);

    // Peers of Problems/Preview/Watch: pane titles, programmatic focus
    // targets, and the same named status regions as before.
    for (const [id, name] of [['graph', 'Graph'], ['publication', 'Publication']] as const) {
      const pane = page.locator(`#${id}`);
      await expect(pane).toHaveClass(/\bpane\b/);
      await expect(pane).toHaveAttribute('tabindex', '-1');
      await expect(pane.getByRole('heading', { name, exact: true, level: 2 })).toBeVisible();
      await expect(pane.getByRole('status', { name: `${name} status`, exact: true })).toHaveCount(1);
    }
  });
}

// The rail only exists in Review (#990). A cold open is Author, so the
// rail's scroll listener must be bound when a later switch mounts it, or
// rail scrolling never moves aria-current — the common path, and now the
// path to Graph and Publication too (#1067).
test('rail scrolling moves aria-current after a cold Author open switches to Review', async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 720 });
  await installApi(page, { density: 'author' });
  await page.getByRole('group', { name: 'Editor density' }).getByRole('button', { name: 'Review', exact: true }).click();
  await expect(page.locator('#problems')).toBeVisible();
  await expect(navLink(page, 'Project')).toHaveAttribute('aria-current', 'true');

  // Park Graph on the reading line with the rail's own scroll alone.
  await page.evaluate(() => {
    const rail = document.querySelector('.workspace-rail') as HTMLElement;
    const graph = document.getElementById('graph') as HTMLElement;
    const line = parseFloat(getComputedStyle(graph).scrollMarginTop) || 0;
    rail.scrollTop += graph.getBoundingClientRect().top - line;
  });
  await expect(navLink(page, 'Graph')).toHaveAttribute('aria-current', 'true');
  await page.evaluate(() => document.querySelector('.workspace-rail')?.scrollTo(0, 0));
  await expect(navLink(page, 'Project')).toHaveAttribute('aria-current', 'true');
  expect(await page.evaluate(() => window.scrollY)).toBe(0);
});

// #1078: --section-nav-h must track the band actually on screen, not the
// one measured at mount. Author's quiet band is shorter than Review's
// (padding-block var(--space-2) vs var(--space-3), and quieter review
// links), so a mode-gated jump that switches densities used to park its
// pane at the stale Author margin — a few px too tight under the taller
// Review band. The same staleness applies to the density toggle, font
// loading, and pill-row wrapping, so the component observes the band's
// box instead of re-measuring only on window resize.
test('a mode-gated density switch republishes the nav height before the pane lands (#1078)', async ({ page }) => {
  // Reduced motion makes the jump instant, so the margin is read once at
  // invocation with no animation frames to blur a stale value.
  await page.emulateMedia({ reducedMotion: 'reduce' });
  // Below 80rem the rail is not its own scroll container, so the window
  // jump parks the section exactly at its scroll-margin-top.
  await page.setViewportSize({ width: 900, height: 800 });
  await installApi(page, { density: 'author' });
  const nav = page.getByRole('navigation', { name: 'Editor sections' });
  const authorHeight = (await nav.boundingBox())!.height;
  const authorPublished = await page.evaluate(() =>
    parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--section-nav-h')));
  expect(Math.abs(authorPublished - authorHeight)).toBeLessThanOrEqual(1);

  // Problems lives in Review: activating the link switches densities and
  // lands in one activation (#990).
  await navLink(page, 'Problems').click();
  await expect(page.locator('#problems')).toBeFocused();

  const landed = await page.evaluate(() => {
    const navEl = document.querySelector('.section-nav');
    const section = document.getElementById('problems');
    if (!navEl || !section) return null;
    return {
      navHeight: navEl.getBoundingClientRect().height,
      published: parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--section-nav-h')),
      margin: parseFloat(getComputedStyle(section).scrollMarginTop),
      top: section.getBoundingClientRect().top
    };
  });
  expect(landed).not.toBeNull();
  // The Review band is taller than Author's quiet one, and the published
  // var now describes it rather than the stale mount-time measurement.
  expect(landed!.navHeight).toBeGreaterThan(authorHeight);
  expect(Math.abs(landed!.published - landed!.navHeight)).toBeLessThanOrEqual(1);
  // scroll-margin-top is the band height plus the 0.75rem gap, and the
  // pane parked exactly there — not at the Author margin.
  expect(Math.abs(landed!.margin - (landed!.navHeight + 12))).toBeLessThanOrEqual(1);
  expect(Math.abs(landed!.top - landed!.margin)).toBeLessThanOrEqual(1);
});

test('nav stays reachable while scrolled and keyboard activation works', async ({ page }) => {
  await installApi(page);
  await page.locator('#watch').scrollIntoViewIfNeeded();
  const nav = page.getByRole('navigation', { name: 'Editor sections' });
  await expect(nav).toBeVisible();
  // Keyboard activation of a nav link follows the same hand-off path.
  await navLink(page, 'Problems').focus();
  await page.keyboard.press('Enter');
  await expect(page.locator('#problems')).toBeFocused();
});

test('arrival highlight collapses to a static cue under reduced motion', async ({ page }) => {
  await installApi(page, { files: [{ path: 'boris.json' }] });
  await page.emulateMedia({ reducedMotion: 'reduce' });
  const publication = page.locator('#publication');
  await navLink(page, 'Publication').click();
  // The class (the attention cue) still applies...
  await expect(publication).toHaveClass(/arrived/, { timeout: 2_000 });
  // The jump is instant, not smooth. #publication is last in the diagnostics
  // rail, but the Source column can be taller, so the window is not always at
  // max scroll. The rest state is: Publication is on screen below the sticky
  // nav.
  const landed = await page.evaluate(() => {
    const el = document.getElementById('publication');
    if (!el) return false;
    const maxScroll = document.documentElement.scrollHeight - window.innerHeight;
    const atMax = Math.abs(window.scrollY - maxScroll) < 2;
    const margin = parseFloat(getComputedStyle(el).scrollMarginTop) || 0;
    const navHeight = document.querySelector('.section-nav')?.getBoundingClientRect().height ?? 0;
    const top = el.getBoundingClientRect().top;
    const parked = Math.abs(top - (navHeight + margin)) < 2;
    const onScreenBelowNav = top >= navHeight - 2 && top < window.innerHeight;
    return atMax || parked || onScreenBelowNav;
  });
  expect(landed).toBe(true);
  await expect(publication).not.toHaveClass(/arrived/, { timeout: 3_000 });
});

test('all seven destinations fit without sideways scrolling on a phone (#1286)', async ({ page }) => {
  await installApi(page);
  await page.setViewportSize({ width: 390, height: 844 });
  const nav = page.getByRole('navigation', { name: 'Editor sections' });
  await expect(nav.getByRole('link')).toHaveCount(7);
  for (const link of await nav.getByRole('link').all()) await expect(link).toBeInViewport({ ratio: 1 });
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBe(390);
  await navLink(page, 'Publication').click();
  await expect(page.locator('#publication')).toHaveClass(/arrived/, { timeout: 2_000 });
  await expect(navLink(page, 'Source')).toBeInViewport({ ratio: 1 });
});

for (const width of [1280, 390]) {
  test(`Preview exposes the frame and Source restores the caret at ${width}px (#1286)`, async ({ page }) => {
    await page.setViewportSize({ width, height: 800 });
    await installApi(page);
    await page.getByRole('button', { name: 'Rebuild preview' }).click();
    const source = page.locator('#source-editor');
    await source.fill('first line\nsecond line');
    await source.press('Home');
    const caret = await source.evaluate((el: HTMLTextAreaElement) => el.selectionStart);
    await navLink(page, 'Preview').press('Enter');
    await expect(page.locator('#preview')).toBeFocused();
    await expect(page.locator('#preview iframe')).toBeInViewport({ ratio: 0.8 });
    await navLink(page, 'Source').press('Enter');
    await expect(source).toBeFocused();
    await expect.poll(() => page.evaluate(() => document.querySelector('#source-editor')!.getBoundingClientRect().top
      - document.querySelector('.section-nav')!.getBoundingClientRect().bottom)).toBeGreaterThan(0);
    expect(await source.evaluate((el: HTMLTextAreaElement) => el.selectionStart)).toBe(caret);
    await expect(source).toHaveValue('first line\nsecond line');
  });
}

test('reverse tabbing from Source keeps Preview this page below the sticky phone nav (#1286)', async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await installApi(page);
  const source = page.locator('#source-editor');
  await source.focus();
  const button = page.getByRole('button', { name: 'Preview this page' });
  await button.evaluate(el => window.scrollBy(0, el.getBoundingClientRect().top + 12));
  await page.keyboard.press('Shift+Tab');
  await expect(button).toBeFocused();
  await expect.poll(() => button.evaluate(el => el.getBoundingClientRect().top
    - document.querySelector('.section-nav')!.getBoundingClientRect().bottom)).toBeGreaterThan(0);
});

test('nav target ids are unique in both pane states', async ({ page }) => {
  await installApi(page);
  const ids = ['project', 'source', 'graph', 'publication', 'problems', 'preview', 'watch'];
  let duplicates = await page.evaluate(ids => {
    return ids.filter(id => document.querySelectorAll(`[id="${id}"]`).length > 1);
  }, ids);
  expect(duplicates).toEqual([]);
  await expect(page.locator('#graph')).toHaveCount(1);
  await expect(page.locator('#graph-empty')).toHaveCount(0);

  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();
  duplicates = await page.evaluate(ids => {
    return ids.filter(id => document.querySelectorAll(`[id="${id}"]`).length > 1);
  }, ids);
  expect(duplicates).toEqual([]);
  await expect(page.locator('#graph')).toHaveCount(1);
  await expect(page.locator('#graph-empty')).toHaveCount(0);
});

test('nav click preserves the token and drops the consumed open param (#943)', async ({ page }) => {
  await installApi(page);
  await navLink(page, 'Problems').click();
  await expect(page.locator('#problems')).toHaveClass(/arrived/, { timeout: 2_000 });

  // The fragment keeps the session token and records the live section;
  // the section id must be the fragment's last param.
  const params = new URLSearchParams(new URL(page.url()).hash.slice(1));
  expect(params.get('token')).toBe('test-session-token');
  expect(params.get('section')).toBe('problems');
  const keys = Array.from(params.keys());
  expect(keys[keys.length - 1]).toBe('section');

  // Reload lands in an authenticated editor (the native guard for a
  // token-wiping URL write), and the section jump is NOT reapplied — the
  // component's spy handles positioning, not launch parsing.
  await page.reload();
  await expect(await expandConnection(page)).toContainText('Connected to boris-editor');
});

test('the open= launch param is consumed and not resurrected by nav clicks', async ({ page }) => {
  await installApi(page, { open: 'content/index.md' });
  // Cold launch: the host-open request carried the launch path.
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();

  await navLink(page, 'Problems').click();
  const params = new URLSearchParams(new URL(page.url()).hash.slice(1));
  expect(params.get('open')).toBeNull();
  expect(params.get('token')).toBe('test-session-token');

  // Reload: `open=` stays consumed. The shell may still open the default
  // launch file (`content/index.md`), but it must not revive the fragment.
  await page.reload();
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();
  const reloaded = new URLSearchParams(new URL(page.url()).hash.slice(1));
  expect(reloaded.get('open')).toBeNull();
  await expect(await expandConnection(page)).toContainText('Connected to boris-editor');
});

test('the Graph nav link is available before a file is open (#970)', async ({ page }) => {
  await installApi(page, { files: [{ path: 'boris.json' }] });
  const graph = navLink(page, 'Graph');
  await expect(graph).not.toHaveAttribute('aria-disabled');
  await expect(graph).not.toHaveAttribute('title');
  await expect(page.locator('#graph')).toHaveCount(1);

  await graph.click();
  await expect(page.locator('#graph')).toHaveClass(/arrived/, { timeout: 2_000 });
  await expect(page.locator('#graph')).toBeFocused();
  expect(new URL(page.url()).hash).toContain('section=graph');
});

test('the Graph nav link still jumps once a file is open', async ({ page }) => {
  await installApi(page);
  await expect(navLink(page, 'Graph')).not.toHaveAttribute('aria-disabled');

  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();
  const graph = navLink(page, 'Graph');
  await expect(graph).not.toHaveAttribute('aria-disabled');

  await graph.click();
  await expect(page.locator('#graph')).toHaveClass(/arrived/, { timeout: 2_000 });
  // Settled, not the instant pre-scroll write: the spy must still name Graph
  // after the jump animates and the 600ms resync fires.
  await waitForJumpToSettle(page);
  await expect(graph).toHaveAttribute('aria-current', 'true');
});

test('a jump keeps currency on the target after the resync window', async ({ page }) => {
  // Reduced motion makes the jump instant, so nothing animates: the only
  // thing that can move currency after the click is the component's 600ms
  // resync. The panes sit in separate columns, so a section that is later in
  // nav order can be positioned above the reading line — that section must
  // not steal currency from the target the author actually jumped to.
  await installApi(page);
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();
  const graph = navLink(page, 'Graph');
  await graph.click();
  await waitForJumpToSettle(page);
  await expect(graph).toHaveAttribute('aria-current', 'true');
});

// The panes occupy different columns per breakpoint: one track at mobile,
// two plus a full-width rail below the desktop breakpoint, and three at
// >=80rem (Project / Source / a rail holding Problems, Preview, Watch,
// Graph, and Publication). Nav order follows reading order, but at desktop
// widths the columns break it — a section later in nav order can sit higher
// on screen, or land at the same reading offset in another column. Currency
// must still follow the pane the author jumped to, in every layout; this
// pins that contract so a future pane that breaks the order-versus-layout
// relationship fails here loudly instead of silently mislabelling the active
// pane.
const NAV_LAYOUTS = [
  // Wide and tall enough that Review's page barely scrolls: nearly every
  // jump clamps short of the reading line.
  { name: 'wide desktop three-column', viewport: { width: 1920, height: 1080 }, columns: 3 },
  { name: 'desktop three-column', viewport: { width: 1440, height: 720 }, columns: 3 },
  { name: 'narrow two-column', viewport: { width: 900, height: 800 }, columns: 2 },
  { name: 'mobile single-column', viewport: { width: 480, height: 800 }, columns: 1 }
];

const NAV_TARGETS = [
  { id: 'project', label: 'Project' },
  { id: 'source', label: 'Source' },
  { id: 'problems', label: 'Problems' },
  { id: 'preview', label: 'Preview' },
  { id: 'watch', label: 'Watch' },
  { id: 'graph', label: 'Graph' },
  { id: 'publication', label: 'Publication' }
];

for (const layout of NAV_LAYOUTS) {
  test(`nav currency follows the jump target in the ${layout.name} layout`, async ({ page }) => {
    await installApi(page);
    await page.setViewportSize(layout.viewport);
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();
    // Every pane must be present, Graph and Publication included, or the
    // scenario does not cover the divergence it claims to cover.
    await expect(page.locator('main section')).toHaveCount(NAV_TARGETS.length);

    // Layout precondition: if the breakpoints ever stop laying the panes out
    // differently, this test would run the same scenario three times and stop
    // guarding anything. Assert the column count the scenario is built on.
    expect(
      await page.evaluate(() => {
        const main = document.querySelector('main');
        return main ? getComputedStyle(main).gridTemplateColumns.split(/\s+/).filter(Boolean).length : 0;
      }),
      `${layout.name}: main grid column count`
    ).toBe(layout.columns);

    for (const target of NAV_TARGETS) {
      await navLink(page, target.label).click();
      await waitForJumpToSettle(page);
      const state = await page.evaluate((id) => {
        const el = document.getElementById(id);
        const maxScroll = document.documentElement.scrollHeight - window.innerHeight;
        return {
          current: (document.querySelector('.section-nav a[aria-current="true"]')?.getAttribute('href') ?? '').slice(1) || null,
          order: Array.from(document.querySelectorAll('.section-nav a')).map(a => a.textContent).join(' > '),
          tops: Array.from(document.querySelectorAll('main section')).map(s => `${s.id}:${Math.round(s.getBoundingClientRect().top)}`).join(' '),
          targetTop: el ? Math.round(el.getBoundingClientRect().top) : null,
          targetMargin: el ? parseFloat(getComputedStyle(el).scrollMarginTop) || 0 : null,
          scrollY: Math.round(window.scrollY),
          maxScroll: Math.round(maxScroll)
        };
      }, target.id);

      // A jump the document cannot satisfy — the window runs out of scroll
      // before the target reaches the reading line — leaves the target
      // resting on screen below the line. It is still the pane the author
      // asked for and is looking at, so it keeps currency there too (#1067);
      // the bottom rule (the last present pane) used to claim it, which
      // pointed at a rail pane that could be clipped out of sight.
      const parked = state.targetTop !== null && state.targetMargin !== null
        && Math.abs(state.targetTop - state.targetMargin) <= 4;
      const expected = target.id;
      // Soft, so one run reports every pane that diverges rather than
      // stopping at the first — a layout regression usually moves several.
      expect.soft(
        state.current,
        `${layout.name}: jumping to ${target.label} left aria-current on ${state.current}; expected ${expected}. ` +
        `parked=${parked} (targetTop=${state.targetTop}, scroll-margin-top=${state.targetMargin}), ` +
        `scrollY=${state.scrollY}/${state.maxScroll}. nav order: ${state.order}. pane tops: ${state.tops}`
      ).toBe(expected);
    }
  });
}

test('modifier-click keeps the native hash-link behavior', async ({ page }) => {
  await installApi(page);
  const before = page.url();
  // control+click must fall through to the browser (no preventDefault), so
  // the component's hand-off path stays an enhancement, not a replacement.
  await navLink(page, 'Preview').click({ modifiers: ['Control'] });
  expect(page.url()).toBe(before);
  await expect(page.locator('#preview')).not.toHaveClass(/arrived/);
});
