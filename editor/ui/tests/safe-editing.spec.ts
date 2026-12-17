import { expect, test, type Page, type Request } from '@playwright/test';

type MockOptions = {
  saveConflict?: boolean;
  saveConflictOnce?: boolean;
  saveDeleted?: boolean;
  saveDeletedOnce?: boolean;
  recovery?: Array<{ path: string; content: string; fingerprint: string }>;
  disk?: string;
  commands?: Partial<Record<string, CommandResult>>;
  authoring?: Array<Record<string, unknown>>;
  graph?: Array<Record<string, unknown>>;
  files?: Array<{ path: string }>;
  inputMode?: 'markdown' | 'cooklang' | 'textile' | 'mixed' | 'empty';
  previewRebuilds?: Array<Record<string, unknown>>;
  publication?: Record<string, unknown>;
  version?: Record<string, unknown>;
  openError?: { error: string };
  saveError?: { error: string };
  hash?: string;
  commandByCall?: CommandResult[];
  recoverySkipped?: number;
  validateState?: Record<string, unknown>;
  failFilesAfter?: number;
  lastOpen?: string | null;
  previewState?: Record<string, unknown>;
  density?: 'author' | 'review';
};

type CommandResult = {
  mode: string;
  exit_code: number | null;
  failure_class: 'success' | 'content' | 'usage' | 'io' | 'terminated';
  compiler_id: string;
  report_version: string | null;
  used_stderr_fallback: boolean;
  problems: Array<{
    severity: 'error' | 'warning' | 'info'; code: string | null; message: string; remediation: string;
    source_path: string | null; line: number | null; column: number | null; id: string | null;
    origin: 'build_report' | 'analysis_report' | 'stderr' | 'process';
    position_confidence: 'exact' | 'best_effort' | 'none'; packet: string;
  }>;
  findings: Array<Record<string, unknown>>;
  impact: Array<Record<string, unknown>>;
  publication_plan?: Record<string, unknown> | null;
  recipe_scale_view?: Record<string, unknown> | null;
  graph_document?: string | null;
  proof_report?: string | null;
};

function commandResult(mode: string, overrides: Partial<CommandResult> = {}): CommandResult {
  return {
    mode, exit_code: 0, failure_class: 'success', compiler_id: 'boris/2026.12.3',
    report_version: null, used_stderr_fallback: false, problems: [], findings: [], impact: [],
    publication_plan: null,
    recipe_scale_view: null,
    graph_document: null,
    proof_report: null,
    ...overrides
  };
}

function cookRecipe() {
  return {
    ingredients: [
      { name: 'spaghetti', quantity: { amount: '400', unit: 'g' }, preparation: '', recipeRef: null },
      { name: 'salt', quantity: { amount: 'some', unit: '' }, preparation: '', recipeRef: null },
      { name: 'pepper-oil', quantity: { amount: '1', unit: 'tbsp' }, preparation: '', recipeRef: 'sauces/pepper-oil' }
    ],
    cookware: [{ name: 'large pot', quantity: { amount: '', unit: '' } }],
    timers: [{ name: 'pasta', quantity: { amount: '9', unit: 'minutes' } }]
  };
}

function cookScaleView() {
  return {
    format: 'boris-recipe-scale',
    schemaVersion: '0.1.0',
    compiler: 'boris/2026.12.3+cooklang',
    factor: { num: 2, den: 1 },
    page: 'carbonara',
    ingredients: [
      { name: 'spaghetti', quantity: { amount: { class: 'scalable', original: '400', scaled: '800' }, unit: 'g' }, preparation: '', recipeRef: null },
      { name: 'salt', quantity: { amount: { class: 'fixed', original: 'some', scaled: 'some' }, unit: '' }, preparation: '', recipeRef: null },
      { name: 'pepper-oil', quantity: { amount: { class: 'scalable', original: '1', scaled: '2' }, unit: 'tbsp' }, preparation: '', recipeRef: 'sauces/pepper-oil' }
    ],
    cookware: [{ name: 'large pot', quantity: { amount: { class: 'empty', original: '', scaled: '' }, unit: '' } }],
    timers: [{ name: 'pasta', quantity: { amount: { class: 'scalable', original: '9', scaled: '9' }, unit: 'minutes' } }]
  };
}

type CompletionEntity = {
  id: string; title: string | null; parent: string | null; role: string; status: string;
  tags: string[]; relations: Array<{ kind: string; target: string }>;
};

function authoringPayload(withGraph = true, entities: CompletionEntity[] = [
  { id: 'guides/intro', title: 'Introduction', parent: null, role: 'trunk', status: 'published', tags: ['guide'], relations: [] }
]) {
  return {
    frontmatter_schema: {
      title: 'Boris frontmatter grammar (schema v1)',
      properties: {
        id: { type: ['string', 'null'], maxLength: 255 },
        title: { type: ['string', 'null'], maxLength: 512 },
        parent: { type: ['string', 'null'], maxLength: 255 },
        status: { type: ['string', 'null'], enum: ['draft', 'published', 'archived', null] },
        tags: { type: 'array', maxItems: 32 },
        relations: { type: 'array', maxItems: 128 },
        published_at: { type: ['string', 'null'] },
        summary: { type: ['string', 'null'], maxLength: 1024 },
        servings: { type: ['string', 'null'], maxLength: 64 }
      }
    },
    completion: withGraph ? {
      format: 'boris-completion-index', schema_version: 1, compiler_id: 'boris/2026.12.3', frozen: true,
      entities,
      relation_kinds: ['depends_on', 'relates_to'], parent_targets: ['guides/intro'],
      layout_slots: ['content', 'title', 'nav']
    } : null,
    completion_status: withGraph ? 'ready' : 'build_required'
  };
}

function graphPayload(ready = true): Record<string, unknown> {
  if (!ready) return { graph: null, graph_status: 'build_required' };
  return {
    graph_status: 'ready',
    graph: {
      schemaVersion: '0.2.0', frozen: true,
      nodes: [
        { index: 0, id: 'guides/intro', sourcePath: 'guides/intro.md', role: 'trunk', parent: null, parentIndex: null, title: 'Introduction', status: 'published', tags: ['guide'], bodyOffset: 20 },
        { index: 1, id: 'guides/intro-tips', sourcePath: 'guides/intro-tips.md', role: 'satellite', parent: 'guides/intro', parentIndex: 0, title: 'Intro Tips', status: 'draft', tags: ['guide'], bodyOffset: 20 },
        { index: 2, id: 'index', sourcePath: 'index.md', role: 'trunk', parent: null, parentIndex: null, title: 'Home', status: 'published', tags: ['home'], bodyOffset: 20 }
      ],
      edges: [
        { from: { type: 'page', value: 'guides/intro-tips' }, to: { type: 'page', value: 'guides/intro' }, kind: 'parent' },
        { from: { type: 'page', value: 'index' }, to: { type: 'page', value: 'guides/intro' }, kind: 'reference' }
      ],
      reverseIndex: [
        { target: { type: 'page', value: 'guides/intro' }, incomingEdges: [0, 1] }
      ],
      nav: [
        { index: 0, id: 'guides/intro', breadcrumb: [0], children: [1], siblings: [] },
        { index: 1, id: 'guides/intro-tips', breadcrumb: [0, 1], children: [], siblings: [] },
        { index: 2, id: 'index', breadcrumb: [2], children: [], siblings: [] }
      ]
    }
  };
}

async function installApi(page: Page, options: MockOptions = {}) {
  let disk = options.disk ?? '# Home\n';
  let fingerprint = 'a'.repeat(64);
  let authoringRequest = 0;
  let graphRequest = 0;
  let previewRebuild = 0;
  let conflictOnceRemaining = options.saveConflictOnce ? 1 : 0;
  let deletedOnceRemaining = options.saveDeletedOnce ? 1 : 0;

  await page.route('**/api/health', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({
      status: 'ok',
      editor_id: 'boris-editor/0.1.0',
      project: { content: true, default_layout: true, publication_profile: true, input_mode: options.inputMode ?? 'markdown' }
    })
  }));
  await page.route('**/api/version', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify(options.version ?? { compiler_id: 'boris/2026.12.3' })
  }));
  let filesGets = 0;
  await page.route('**/api/files', async route => {
    filesGets += 1;
    if (options.failFilesAfter !== undefined && filesGets > options.failFilesAfter) {
      await route.fulfill({
        status: 503,
        contentType: 'application/json',
        body: JSON.stringify({ error: 'host_unavailable' })
      });
      return;
    }
    await route.fulfill({
      contentType: 'application/json',
      body: JSON.stringify({
        files: options.files ?? [{ path: 'boris.json' }, { path: 'content/index.md' }],
        last_open: options.lastOpen ?? null
      })
    });
  });
  await page.route('**/api/recovery', route => route.fulfill({
    contentType: 'application/json', body: JSON.stringify({ snapshots: options.recovery ?? [], skipped: options.recoverySkipped ?? 0 })
  }));
  await page.route('**/api/files/probe', async route => {
    const body = route.request().postDataJSON() as { fingerprint?: string };
    await route.fulfill({
      contentType: 'application/json',
      body: JSON.stringify({
        status: 'unchanged',
        fingerprint: body.fingerprint ?? 'a'.repeat(64),
        read_only: false
      })
    });
  });
  await page.route('**/api/files/open', async route => {
    if (options.openError) {
      await route.fulfill({
        status: 413,
        contentType: 'application/json',
        body: JSON.stringify({ error: options.openError.error })
      });
      return;
    }
    const { path } = route.request().postDataJSON() as { path: string };
    await route.fulfill({
      contentType: 'application/json',
      body: JSON.stringify({ status: 'opened', path, content: disk, fingerprint, read_only: false })
    });
  });
  let commandCall = 0;
  await page.route('**/api/files/save', async route => {
    if (options.saveError) {
      await route.fulfill({
        status: 413,
        contentType: 'application/json',
        body: JSON.stringify({ error: options.saveError.error })
      });
      return;
    }
    const body = route.request().postDataJSON() as { path: string; content: string };
    if (options.saveConflict || conflictOnceRemaining > 0) {
      if (conflictOnceRemaining > 0) conflictOnceRemaining -= 1;
      await route.fulfill({
        status: 409,
        contentType: 'application/json',
        body: JSON.stringify({
          status: 'conflict', path: body.path, content: '# Changed elsewhere\n',
          fingerprint: 'b'.repeat(64), read_only: false
        })
      });
      return;
    }
    if (options.saveDeleted || deletedOnceRemaining > 0) {
      if (deletedOnceRemaining > 0) deletedOnceRemaining -= 1;
      await route.fulfill({
        status: 409,
        contentType: 'application/json',
        body: JSON.stringify({ status: 'deleted', path: body.path })
      });
      return;
    }
    disk = body.content;
    fingerprint = 'c'.repeat(64);
    await route.fulfill({
      contentType: 'application/json',
      body: JSON.stringify({ status: 'saved', path: body.path, content: disk, fingerprint, read_only: false })
    });
  });
  for (const endpoint of ['snapshot', 'clear']) {
    await page.route(`**/api/recovery/${endpoint}`, route => route.fulfill({
      contentType: 'application/json', body: JSON.stringify({ status: endpoint === 'snapshot' ? 'snapshotted' : 'cleared' })
    }));
  }
  await page.route('**/api/files/create', async route => {
    const { path, content } = route.request().postDataJSON() as { path: string; content: string };
    await route.fulfill({
      status: 201, contentType: 'application/json',
      body: JSON.stringify({ status: 'created', path, content, fingerprint: 'd'.repeat(64), read_only: false })
    });
  });
  for (const endpoint of ['rename', 'delete']) {
    await page.route(`**/api/files/${endpoint}`, route => route.fulfill({
      contentType: 'application/json', body: JSON.stringify({ status: endpoint === 'rename' ? 'renamed' : 'deleted' })
    }));
  }
  await page.route('**/api/commands/run', async route => {
    const { mode } = route.request().postDataJSON() as { mode: string };
    const queued = options.commandByCall;
    const payload = queued
      ? queued[Math.min(commandCall, queued.length - 1)]
      : (options.commands?.[mode] ?? commandResult(mode));
    commandCall += 1;
    await route.fulfill({
      contentType: 'application/json',
      body: JSON.stringify(payload)
    });
  });
  // The validation daemon state endpoint is only consulted when the host
  // advertises `validate_watch`; the default response keeps the daemon off.
  await page.route('**/api/validate-state', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify(options.validateState ?? { supported: false, state: 'idle', cycle: 0, failure_class: null, problems_count: 0 })
  }));
  // Watch daemon endpoints (additive, #938): the default mock answers 404 —
  // the shape of a host whose backend does not exist yet — so the shell's
  // honest `supported: false` path is exercised in every test.
  await page.route('**/api/watch/state', route => route.fulfill({
    status: 404, contentType: 'application/json', body: JSON.stringify({ error: 'not_found' })
  }));
  await page.route('**/api/watch/events?*', route => route.fulfill({
    status: 404, contentType: 'application/json', body: JSON.stringify({ error: 'not_found' })
  }));
  for (const endpoint of ['start', 'stop']) {
    await page.route(`**/api/watch/${endpoint}`, route => route.fulfill({
      status: 404, contentType: 'application/json', body: JSON.stringify({ error: 'not_found' })
    }));
  }
  await page.route('**/api/authoring', route => {
    const sequence = options.authoring ?? [authoringPayload()];
    const body = sequence[Math.min(authoringRequest, sequence.length - 1)];
    authoringRequest += 1;
    return route.fulfill({ contentType: 'application/json', body: JSON.stringify(body) });
  });
  await page.route('**/api/graph', route => {
    const sequence = options.graph ?? [graphPayload()];
    const body = sequence[Math.min(graphRequest, sequence.length - 1)];
    graphRequest += 1;
    return route.fulfill({ contentType: 'application/json', body: JSON.stringify(body) });
  });
  await page.route('**/api/publication', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify(options.publication ?? {
      profiles: [{ path: 'boris.json' }],
      proof: null
    })
  }));
  await page.route('**/api/preview/state', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify(options.previewState ?? {
      phase: 'idle', generation: 0, exit_code: null, used_stderr_fallback: false,
      message: 'Preview has not been built yet.', preview_url: 'https://preview.invalid/?token=test'
    })
  }));
  await page.route('**/api/preview/rebuild', route => {
    const sequence = options.previewRebuilds ?? [{ phase: 'success', generation: 1, exit_code: 0, used_stderr_fallback: false, message: 'Preview is current from a successful Boris incremental build.', preview_url: 'https://preview.invalid/?token=test' }];
    const body = sequence[Math.min(previewRebuild, sequence.length - 1)];
    previewRebuild += 1;
    return route.fulfill({ contentType: 'application/json', body: JSON.stringify(body) });
  });
  await page.route('https://preview.invalid/**', route => route.fulfill({ contentType: 'text/html', body: '<h1>Compiler output</h1>' }));
  // This suite exercises the full pane chrome (Problems, Preview, Watch,
  // Graph, Publication), which lives in Review density (#990); the default
  // Author view is covered by density-modes.spec.ts.
  if (options.density !== 'author') {
    await page.addInitScript(() => localStorage.setItem('boris-editor-density', 'review'));
  }
  await page.goto(options.hash ?? '/#token=test-session-token');
}

// The connection readout is a chip (#993): the live region carries the short
// label, and the honest sentence is one activation away. Assertions that are
// about the sentence expand the chip first instead of weakening to the label.
async function expandConnection(page: Page) {
  // The chip is a sibling of the text-only live region, not a descendant (#993).
  const toggle = page.locator('.connection-chip');
  if ((await toggle.getAttribute('aria-expanded')) !== 'true') await toggle.click();
  return page.locator('.connection-detail');
}

test('semantic shell and file tree expose stable keyboard and accessible names', async ({ page }) => {
  await installApi(page);
  await expect(page.getByRole('heading', { name: 'Boris Editor', level: 1 })).toBeVisible();
  await expect(page.getByRole('navigation', { name: 'Editor sections' })).toBeVisible();
  await expect(page.getByRole('navigation', { name: 'Project files' })).toBeVisible();
  for (const name of ['Project', 'Source', 'Graph', 'Publication', 'Problems', 'Preview']) {
    const link = page.getByRole('link', { name, exact: true });
    await expect(link).toBeVisible();
    await expect(link).toHaveText(name);
  }
  for (const name of ['Create file', 'Rename file', 'Delete file', 'Undo', 'Redo', 'Save file']) {
    const button = page.getByRole('button', { name, exact: true });
    await expect(button).toHaveText(name);
  }
  await expect(await expandConnection(page)).toContainText('Connected to boris-editor/0.1.0.');
  const tree = await page.getByRole('navigation', { name: 'Project files' }).ariaSnapshot();
  expect(tree).toContain('button "content/index.md"');
});

test('source editing, undo, redo, and explicit save work without a pointer', async ({ page }) => {
  await installApi(page);
  const file = page.getByRole('button', { name: 'content/index.md', exact: true });
  await file.focus();
  await page.keyboard.press('Enter');

  const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
  await expect(editor).toHaveValue('# Home\n');
  const recoveryRequest = page.waitForRequest('**/api/recovery/snapshot');
  await editor.fill('# Draft\n');
  await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();
  expect((await recoveryRequest).postDataJSON()).toMatchObject({
    path: 'content/index.md', content: '# Draft\n', fingerprint: 'a'.repeat(64)
  });
  await file.click();
  await expect(editor).toHaveValue('# Draft\n');
  await editor.focus();
  await page.keyboard.press('Control+z');
  await expect(editor).toHaveValue('# Home\n');
  await page.keyboard.press('Control+Shift+z');
  await expect(editor).toHaveValue('# Draft\n');
  await page.keyboard.press('Control+s');
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Saved content/index.md.');
  await expect(page.getByText('Saved on disk', { exact: true })).toBeVisible();
});

test('typing a short line coalesces into one undo step (#972)', async ({ page }) => {
  await installApi(page);
  const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
  await expect(editor).toHaveValue('# Home\n');
  await editor.focus();
  await editor.evaluate((element: HTMLTextAreaElement) => {
    element.setSelectionRange(element.value.length, element.value.length);
  });
  await editor.pressSequentially('UXTESTLINE');
  await expect(editor).toHaveValue('# Home\nUXTESTLINE');
  await page.getByRole('button', { name: 'Undo', exact: true }).click();
  await expect(editor).toHaveValue('# Home\n');
  await page.getByRole('button', { name: 'Redo', exact: true }).click();
  await expect(editor).toHaveValue('# Home\nUXTESTLINE');
});

test('external edits open an explicit two-version conflict dialog', async ({ page }) => {
  await installApi(page, { saveConflict: true });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Mine\n');
  await page.getByRole('button', { name: 'Save file', exact: true }).click();

  const dialog = page.getByRole('dialog', { name: 'External changes detected' });
  await expect(dialog).toBeVisible();
  await expect(dialog.getByRole('textbox', { name: 'Your unsaved version' })).toHaveValue('# Mine\n');
  await expect(dialog.getByRole('textbox', { name: 'Current disk version' })).toHaveValue('# Changed elsewhere\n');
  for (const name of ['Keep editing', 'Load disk version', 'Replace disk version']) {
    await expect(dialog.getByRole('button', { name: new RegExp(name) })).toContainText(name);
  }
  await dialog.getByRole('button', { name: 'Load disk version' }).click();
  await expect(dialog).toBeHidden();
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# Changed elsewhere\n');
});

test('conflict compare panes open scrolled to the top (#984)', async ({ page }) => {
  const longUnsaved = Array.from({ length: 120 }, (_, index) => `unsaved line ${index + 1} of a long buffer.`).join('\n');
  await installApi(page, { saveConflict: true });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill(longUnsaved);
  await page.getByRole('button', { name: 'Save file', exact: true }).click();

  const dialog = page.getByRole('dialog', { name: 'External changes detected' });
  await expect(dialog).toBeVisible();
  const unsaved = dialog.locator('#unsaved-version');
  const disk = dialog.locator('#disk-version');
  await expect(unsaved).toHaveValue(longUnsaved);
  expect(await unsaved.evaluate((node) => {
    const area = node as HTMLTextAreaElement;
    return { top: area.scrollTop, overflows: area.scrollHeight > area.clientHeight };
  })).toEqual({ top: 0, overflows: true });
  expect(await disk.evaluate((node) => (node as HTMLTextAreaElement).scrollTop)).toBe(0);
  await expect(dialog.getByRole('button', { name: /Replace disk version/ })).toBeFocused();
});

test('Enter confirms the Delete dialog primary action with a visible hint (#462)', async ({ page }) => {
  await installApi(page);
  let deleteRequests = 0;
  page.on('request', request => {
    if (request.url().includes('/api/files/delete')) deleteRequests += 1;
  });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('button', { name: 'Delete file', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Delete file' });
  await expect(dialog).toBeVisible();
  const confirm = dialog.getByRole('button', { name: /Delete content\/index\.md/ });
  await expect(confirm).toContainText('Enter');
  await expect(dialog.getByRole('button', { name: /Cancel/ })).toContainText('Esc');
  await expect(confirm).toBeFocused();
  const deleteRequest = page.waitForRequest('**/api/files/delete');
  await page.keyboard.press('Enter');
  expect((await deleteRequest).postDataJSON()).toMatchObject({ path: 'content/index.md', confirmed: true });
  await expect(dialog).toBeHidden();
  expect(deleteRequests).toBe(1);
});

test('Enter confirms the conflict dialog primary action with a visible hint (#462)', async ({ page }) => {
  await installApi(page, { saveConflictOnce: true });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Mine\n');
  await page.getByRole('button', { name: 'Save file', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'External changes detected' });
  await expect(dialog).toBeVisible();
  const primary = dialog.getByRole('button', { name: /Replace disk version/ });
  await expect(primary).toBeFocused();
  await expect(primary).toContainText('Enter');
  const saveRequest = page.waitForRequest('**/api/files/save');
  await page.keyboard.press('Enter');
  expect((await saveRequest).postDataJSON()).toMatchObject({
    path: 'content/index.md', content: '# Mine\n', fingerprint: 'b'.repeat(64)
  });
  await expect(dialog).toBeHidden();
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Saved content/index.md.');
});

test('Create and Rename dialogs show visible Enter and Esc key hints (#462)', async ({ page }) => {
  await installApi(page);
  await page.getByRole('button', { name: 'Create file', exact: true }).click();
  const create = page.getByRole('dialog', { name: 'Create file' });
  await expect(create.getByRole('button', { name: 'Create file', exact: true })).toContainText('Enter');
  await expect(create.getByRole('button', { name: 'Cancel', exact: true })).toContainText('Esc');
  await expect(create.getByRole('button', { name: 'Create fileEnter' })).toHaveCount(0);
  await expect(create.getByRole('button', { name: 'CancelEsc' })).toHaveCount(0);
  await page.keyboard.press('Escape');
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('button', { name: 'Rename file', exact: true }).click();
  const rename = page.getByRole('dialog', { name: 'Rename file' });
  await expect(rename.getByRole('button', { name: 'Rename file', exact: true })).toContainText('Enter');
  await expect(rename.getByRole('button', { name: 'Cancel', exact: true })).toContainText('Esc');
});

test('New page preserves a custom path and parent on collision, then hands off to the body (#1285)', async ({ page }) => {
  await installApi(page, { graph: [graphPayload(false), graphPayload(true)] });
  const open = page.getByRole('button', { name: 'New page', exact: true });
  const title = page.getByRole('textbox', { name: 'Title', exact: true });
  const path = page.getByRole('textbox', { name: 'New file path' });
  let writes = 0;
  await page.route('**/api/files/create', route => {
    writes++;
    return writes === 1 ? route.fulfill({ status: 409, json: { error: 'path_already_exists' } }) : route.fallback();
  });
  await open.click();
  await expect(title).toBeFocused();
  await title.fill('Discard');
  await page.keyboard.press('Escape');
  await expect(open).toBeFocused();
  expect(writes).toBe(0);
  await open.press('Enter');
  await title.fill('Kyoto notes');
  await expect(path).toHaveValue('content/kyoto-notes.md');
  await page.getByRole('button', { name: 'Load parents from Boris' }).press('Enter');
  const parent = page.locator('#page-parent');
  await expect(parent).toBeFocused();
  await parent.selectOption('index');
  await path.fill('content/index.md');
  await title.fill('Kyoto');
  await title.press('Enter');
  await expect(page.getByRole('dialog').getByRole('alert')).toContainText('already exists');
  await expect(path).toHaveValue('content/index.md');
  await expect(title).toHaveValue('Kyoto');
  await expect(parent).toHaveValue('index');
  await path.fill('content/notes/trip.md');
  await path.press('Enter');
  const source = page.locator('#source-editor');
  await expect(source).toBeFocused();
  await page.keyboard.type('Morning.');
  await expect(source).toHaveValue('---\ntitle: Kyoto\nparent: index\n---\n\n# Kyoto\n\nMorning.');
  expect(writes).toBe(2);
});

test('saving keeps the caret readout and highlight on the insertion line', async ({ page }) => {
  await installApi(page);
  const source = page.locator('#source-editor');
  await source.fill('An opening.\nA second line.');
  await source.press('ArrowLeft');
  await expect(page.locator('.source-caret')).toHaveText('Line 2, column 14');
  await source.press('Control+s');
  await expect(page.locator('.editing-status')).toContainText('Saved content/index.md');
  await expect(page.locator('.source-caret')).toHaveText('Line 2, column 14');
  await expect(page.locator('.source-gutter-line.current')).toHaveText('2');
  await page.keyboard.type(' here');
  await expect(source).toHaveValue('An opening.\nA second line here.');
});

test('Preview this page uses the compiler route, follows rename and separates site browsing (#1284)', async ({ page }) => {
  const current = {
    phase: 'success', generation: 1, message: 'Preview is current.', preview_url: 'https://preview.invalid/?token=test',
    routes: [{ source_path: 'content/notes/trip.md', entity_id: 'travel/japan', output_path: 'travel/japan.html' }]
  };
  await installApi(page, {
    density: 'author', files: [{ path: 'content/notes/trip.md' }, { path: 'boris.json' }],
    lastOpen: 'content/notes/trip.md', previewState: current,
    previewRebuilds: [{ ...current, generation: 2, routes: [{ source_path: 'content/notes/kyoto.md', entity_id: 'guide', output_path: 'guide.html' }] }]
  });
  const jump = page.getByRole('button', { name: 'Preview this page' });
  const frame = page.getByTitle('Boris site preview');
  await jump.press('Enter');
  await expect(frame).toHaveAttribute('src', 'https://preview.invalid/travel/japan.html?token=test&generation=1');
  await page.getByRole('button', { name: 'Rename file', exact: true }).click();
  await page.locator('#rename-path').fill('content/notes/kyoto.md');
  await page.keyboard.press('Enter');
  await expect(frame).toHaveAttribute('src', /\/guide\.html\?token=test&generation=2/);
  await page.getByRole('button', { name: 'Browse site' }).click();
  await expect(frame).toHaveAttribute('src', 'https://preview.invalid/?token=test&generation=2');
  await page.getByRole('button', { name: 'boris.json', exact: true }).click();
  await jump.click();
  await expect(page.locator('#preview')).toContainText('No rendered page for boris.json');
  await page.locator('#source-editor').fill('Unsaved');
  await jump.click();
  await expect(page.locator('#preview')).toContainText('Unsaved edits are not in Preview');
  await expect(page.locator('#source-editor')).toHaveValue('Unsaved');
});

test('Preview this page waits for a pending build instead of opening an old route (#1284)', async ({ page }) => {
  const current = {
    phase: 'success', generation: 1, message: 'Preview is current.', preview_url: 'https://preview.invalid/?token=test',
    routes: [{ source_path: 'content/index.md', entity_id: 'old', output_path: 'old.html' }]
  };
  await installApi(page, { previewState: current });
  const jump = page.getByRole('button', { name: 'Preview this page' });
  await expect(jump).toBeEnabled();
  let release!: () => void;
  const held = new Promise<void>(resolve => { release = resolve; });
  await page.route('**/api/preview/rebuild', async route => {
    await held;
    await route.fulfill({ json: {
      ...current, generation: 2,
      routes: [{ source_path: 'content/index.md', entity_id: 'new', output_path: 'new.html' }]
    } });
  });
  const requested = page.waitForRequest('**/api/preview/rebuild');
  await page.getByRole('button', { name: 'Rebuild preview' }).click();
  await requested;
  await jump.click();
  const frame = page.getByTitle('Boris site preview');
  await expect(frame).toHaveCount(0);
  release();
  await expect(frame).toHaveAttribute('src', 'https://preview.invalid/new.html?token=test&generation=2');
});

test('deleting the previewed page returns to site browsing even if its path is reused (#1284)', async ({ page }) => {
  const path = 'content/notes/trip.md';
  const current = {
    phase: 'success', generation: 1, message: 'Preview is current.', preview_url: 'https://preview.invalid/?token=test',
    routes: [{ source_path: path, entity_id: 'trip', output_path: 'trip.html' }]
  };
  await installApi(page, {
    files: [{ path }], lastOpen: path, previewState: current,
    previewRebuilds: [{ ...current, generation: 2, routes: [] }, { ...current, generation: 3 }]
  });
  const frame = page.getByTitle('Boris site preview');
  await page.getByRole('button', { name: 'Preview this page' }).click();
  await expect(frame).toHaveAttribute('src', /\/trip\.html\?/);
  await page.getByRole('button', { name: 'Delete file', exact: true }).click();
  await page.getByRole('dialog', { name: 'Delete file' }).getByRole('button', { name: /Delete content/ }).click();
  await expect(frame).toHaveAttribute('src', 'https://preview.invalid/?token=test&generation=2');
  await expect(page.locator('#preview')).not.toContainText(path);
  await page.getByRole('button', { name: 'Create file', exact: true }).click();
  await page.getByRole('textbox', { name: 'New file path' }).fill(path);
  await page.keyboard.press('Enter');
  await expect(frame).toHaveAttribute('src', 'https://preview.invalid/?token=test&generation=3');
});

test('Create file path errors stay inside the dialog (#973)', async ({ page }) => {
  await installApi(page);
  let createRequests = 0;
  page.on('request', request => {
    if (request.url().includes('/api/files/create')) createRequests += 1;
  });
  await page.getByRole('button', { name: 'Create file', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Create file' });
  await dialog.getByRole('textbox', { name: 'New file path' }).fill('README.md');
  await dialog.getByRole('button', { name: 'Create file', exact: true }).click();
  await expect(dialog).toBeVisible();
  await expect(dialog.getByRole('alert')).toContainText('paths must be boris.json or under content/ or themes/');
  expect(createRequests).toBe(0);
});

test('a created file stays in Project files when the list refresh fails', async ({ page }) => {
  await installApi(page, { failFilesAfter: 1 });
  await page.getByRole('button', { name: 'Create file', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Create file' });
  await dialog.getByRole('textbox', { name: 'New file path' }).fill('content/bf-fail-retry.md');
  await dialog.getByRole('button', { name: 'Create file', exact: true }).click();
  await expect(dialog).toBeHidden();
  await expect(page.getByRole('textbox', { name: 'Source for content/bf-fail-retry.md' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'content/bf-fail-retry.md', exact: true })).toBeVisible();
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Created content/bf-fail-retry.md.');
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('The project file list could not be refreshed.');
});

test('recovery is announced and restored only on an explicit named action', async ({ page }) => {
  await installApi(page, {
    recovery: [{ path: 'content/index.md', content: '# Recovered draft\n', fingerprint: 'a'.repeat(64) }]
  });
  const recovery = page.getByRole('complementary', { name: 'Recovered unsaved work' });
  await expect(recovery).toBeVisible();
  const restore = recovery.getByRole('button', { name: 'Restore content/index.md', exact: true });
  await expect(restore).toHaveText('Restore content/index.md');
  await restore.focus();
  await page.keyboard.press('Enter');
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# Recovered draft\n');
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Recovered unsaved work');
});

test('restoring recovered work while dirty offers Save & restore and Discard & restore (#462)', async ({ page }) => {
  await installApi(page, {
    recovery: [{ path: 'content/guides/getting-started.md', content: '# Recovered guide\n', fingerprint: 'a'.repeat(64) }]
  });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
  await editor.fill('# Draft\n');
  await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();

  const recovery = page.getByRole('complementary', { name: 'Recovered unsaved work' });
  const restore = recovery.getByRole('button', { name: 'Restore content/guides/getting-started.md', exact: true });
  await restore.click();
  const dialog = page.getByRole('dialog', { name: 'Unsaved changes' });
  await expect(dialog).toBeVisible();
  await expect(dialog.locator('p').first()).toContainText('content/guides/getting-started.md');
  await expect(dialog.getByRole('button', { name: /Save & restore/ })).toContainText('Save & restore');

  // Cancel keeps the dirty buffer and does not restore.
  await dialog.getByRole('button', { name: /Cancel/ }).click();
  await expect(dialog).toBeHidden();
  await expect(editor).toHaveValue('# Draft\n');

  // Discard & restore drops the buffer without saving, then restores the recovered work.
  let saveRequests = 0;
  page.on('request', request => {
    if (request.url().includes('/api/files/save')) saveRequests += 1;
  });
  const openRequest = page.waitForRequest('**/api/files/open');
  await restore.click();
  await page.getByRole('dialog', { name: 'Unsaved changes' }).getByRole('button', { name: /Discard & restore/ }).click();
  expect((await openRequest).postDataJSON()).toMatchObject({ path: 'content/guides/getting-started.md' });
  expect(saveRequests).toBe(0);
  await expect(page.getByRole('textbox', { name: 'Source for content/guides/getting-started.md' })).toHaveValue('# Recovered guide\n');
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Recovered unsaved work for content/guides/getting-started.md.');
});

test('native file dialogs are keyboard-dismissible and all controls have visible names', async ({ page }) => {
  await installApi(page);
  const create = page.getByRole('button', { name: 'Create file', exact: true });
  await create.focus();
  await page.keyboard.press('Enter');
  const dialog = page.getByRole('dialog', { name: 'Create file' });
  await expect(dialog).toBeVisible();
  await expect(dialog.getByRole('textbox', { name: 'New file path' })).toBeFocused();
  await expect(dialog.getByRole('button', { name: /Cancel/ })).toContainText('Cancel');
  await page.keyboard.press('Escape');
  await expect(dialog).toBeHidden();
});

test('Enter in the Create file path input submits the primary action exactly once (#459)', async ({ page }) => {
  await installApi(page);
  let createRequests = 0;
  page.on('request', request => {
    if (request.url().includes('/api/files/create')) createRequests += 1;
  });
  await page.getByRole('button', { name: 'Create file', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Create file' });
  await expect(dialog).toBeVisible();
  const input = dialog.getByRole('textbox', { name: 'New file path' });
  await input.fill('content/posts/new-post.md');
  await input.press('Enter');
  await expect(dialog).toBeHidden();
  expect(createRequests).toBe(1);
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Created content/posts/new-post.md.');
});

test('Enter in the Rename file path input submits the primary action exactly once (#459)', async ({ page }) => {
  await installApi(page);
  let renameRequests = 0;
  page.on('request', request => {
    if (request.url().includes('/api/files/rename')) renameRequests += 1;
  });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('button', { name: 'Rename file', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Rename file' });
  await expect(dialog).toBeVisible();
  const request = page.waitForRequest('**/api/files/rename');
  const input = dialog.getByRole('textbox', { name: 'New file path' });
  await input.fill('content/posts/moved.md');
  await input.press('Enter');
  expect((await request).postDataJSON()).toMatchObject({ path: 'content/index.md', new_path: 'content/posts/moved.md' });
  await expect(dialog).toBeHidden();
  expect(renameRequests).toBe(1);
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Renamed content/index.md to content/posts/moved.md.');
});

test('Enter with an invalid Create path does not submit (#459)', async ({ page }) => {
  await installApi(page);
  let createRequests = 0;
  page.on('request', request => {
    if (request.url().includes('/api/files/create')) createRequests += 1;
  });
  await page.getByRole('button', { name: 'Create file', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Create file' });
  const input = dialog.getByRole('textbox', { name: 'New file path' });
  await input.fill('   ');
  await input.press('Enter');
  await expect(dialog).toBeVisible();
  expect(createRequests).toBe(0);
});

test('empty Create path disables the submit until a path appears', async ({ page }) => {
  // Silent-failure sweep: createFile() early-returns on an empty path, so the
  // honest fix is a natively disabled submitter — visible state, and the
  // browser refuses implicit Enter submission while the only submitter is
  // disabled. Assert the request never fires at all.
  await installApi(page);
  let createRequests = 0;
  page.on('request', request => {
    if (request.url().includes('/api/files/create')) createRequests += 1;
  });
  await page.getByRole('button', { name: 'Create file', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Create file' });
  await expect(dialog).toBeVisible();
  const input = dialog.getByRole('textbox', { name: 'New file path' });
  const submit = dialog.getByRole('button', { name: /Create file/ });
  await expect(submit).toBeEnabled(); // dialog opens prefilled
  await input.fill('');
  await expect(submit).toBeDisabled();
  await input.press('Enter');
  await expect(dialog).toBeVisible();
  await page.waitForTimeout(200);
  expect(createRequests).toBe(0);
  await input.fill('content/posts/recovered.md');
  await expect(submit).toBeEnabled();
});

test('empty Rename path disables the submit until a path appears', async ({ page }) => {
  // Same silent failure in renameFile(): clearing the input and pressing
  // Enter used to do nothing. The disabled submitter states why.
  await installApi(page);
  let renameRequests = 0;
  page.on('request', request => {
    if (request.url().includes('/api/files/rename')) renameRequests += 1;
  });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('button', { name: 'Rename file', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Rename file' });
  await expect(dialog).toBeVisible();
  const input = dialog.getByRole('textbox', { name: 'New file path' });
  const submit = dialog.getByRole('button', { name: /Rename file/ });
  await expect(submit).toBeEnabled();
  await input.fill('');
  await expect(submit).toBeDisabled();
  await input.press('Enter');
  await expect(dialog).toBeVisible();
  await page.waitForTimeout(200);
  expect(renameRequests).toBe(0);
});

test('the Create file primary button still submits the same action (#459)', async ({ page }) => {
  await installApi(page);
  let createRequests = 0;
  page.on('request', request => {
    if (request.url().includes('/api/files/create')) createRequests += 1;
  });
  await page.getByRole('button', { name: 'Create file', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Create file' });
  await dialog.getByRole('textbox', { name: 'New file path' }).fill('content/posts/button-post.md');
  await dialog.getByRole('button', { name: /Create file/ }).click();
  await expect(dialog).toBeHidden();
  expect(createRequests).toBe(1);
});

test('Delete dialog falls back to a named placeholder when no file is selected (#461)', async ({ page }) => {
  await installApi(page, { files: [{ path: 'boris.json' }] });
  const dialog = page.locator('dialog').filter({ has: page.locator('#delete-heading') });
  expect(await dialog.locator('p').first().textContent()).toBe(
    'Delete selected file? This changes the project immediately and cannot be undone in Boris Editor.'
  );
  expect(await dialog.locator('.dialog-actions .danger').textContent()).toContain('Delete file');
});

test('Delete dialog names the selected file and deletes exactly once (#461)', async ({ page }) => {
  await installApi(page);
  let deleteRequests = 0;
  page.on('request', request => {
    if (request.url().includes('/api/files/delete')) deleteRequests += 1;
  });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Delete file' });
  await page.getByRole('button', { name: 'Delete file', exact: true }).click();
  await expect(dialog).toBeVisible();
  await expect(dialog.locator('p').first()).toContainText('Delete content/index.md?');
  const deleteRequest = page.waitForRequest('**/api/files/delete');
  await dialog.getByRole('button', { name: /Delete content\/index\.md/ }).click();
  expect((await deleteRequest).postDataJSON()).toMatchObject({ path: 'content/index.md', confirmed: true });
  await expect(dialog).toBeHidden();
  expect(deleteRequests).toBe(1);
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Deleted content/index.md.');
});

test('Skip to workspace moves focus to the workspace landmark and keeps the session token (#447)', async ({ page }) => {
  await installApi(page);
  const skipLink = page.getByRole('link', { name: 'Skip to workspace' });
  const workspace = page.locator('main#workspace');
  await expect(workspace).toHaveAttribute('tabindex', '-1');
  await page.keyboard.press('Tab');
  await expect(skipLink).toBeFocused();
  await page.keyboard.press('Enter');
  await expect(workspace).toBeFocused();
  expect(await page.evaluate(() => window.location.hash)).toContain('token=');
  await page.evaluate(() => (document.querySelector('.skip-link') as HTMLAnchorElement).click());
  await expect(workspace).toBeFocused();
  expect(await page.evaluate(() => window.location.hash)).toContain('token=');
});

test('modal dialogs trap keyboard focus while open (#460)', async ({ page }) => {
  await installApi(page);
  const dialog = page.getByRole('dialog', { name: 'Create file' });
  await page.getByRole('button', { name: 'Create file', exact: true }).click();
  await expect(dialog).toBeVisible();
  const insideDialog = () => page.evaluate(() => {
    const el = document.activeElement;
    return el instanceof HTMLElement && Boolean(el.closest('dialog'));
  });
  for (let i = 0; i < 8; i++) {
    await page.keyboard.press('Tab');
    expect(await insideDialog()).toBe(true);
  }
  await expect(dialog.getByRole('button', { name: /Create file/ })).toBeFocused();
  for (let i = 0; i < 8; i++) {
    await page.keyboard.press('Shift+Tab');
    expect(await insideDialog()).toBe(true);
  }
  await expect(dialog.getByRole('textbox', { name: 'New file path' })).toBeFocused();
});

test('switching files while dirty offers Cancel and Save & Switch (#462)', async ({ page }) => {
  await installApi(page);
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
  await editor.fill('# Draft\n');
  await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();

  const dialog = page.getByRole('dialog', { name: 'Unsaved changes' });
  const target = page.getByRole('button', { name: 'boris.json', exact: true });
  await target.click();
  await expect(dialog).toBeVisible();
  await expect(dialog.getByRole('heading', { name: /content\/index\.md/ })).toBeVisible();
  await expect(dialog.locator('p').first()).toContainText('boris.json');

  // Cancel keeps the current file and its unsaved buffer.
  await dialog.getByRole('button', { name: /Cancel/ }).click();
  await expect(dialog).toBeHidden();
  await expect(editor).toHaveValue('# Draft\n');
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();

  // Save & Switch persists the buffer, then opens the target.
  const saveRequest = page.waitForRequest('**/api/files/save');
  const openRequest = page.waitForRequest('**/api/files/open');
  await target.click();
  await page.getByRole('dialog', { name: 'Unsaved changes' }).getByRole('button', { name: /Save & switch/ }).click();
  expect((await saveRequest).postDataJSON()).toMatchObject({ path: 'content/index.md', content: '# Draft\n' });
  expect((await openRequest).postDataJSON()).toMatchObject({ path: 'boris.json' });
  await expect(page.getByRole('textbox', { name: 'Source for boris.json' })).toBeVisible();
  await expect(page.getByText('Saved on disk', { exact: true })).toBeVisible();
});

test('Discard & Switch drops the dirty buffer without saving and opens the target (#462)', async ({ page }) => {
  await installApi(page);
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Discard me\n');
  await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();
  let saveRequests = 0;
  page.on('request', request => {
    if (request.url().includes('/api/files/save')) saveRequests += 1;
  });
  const openRequest = page.waitForRequest('**/api/files/open');
  await page.getByRole('button', { name: 'boris.json', exact: true }).click();
  await page.getByRole('dialog', { name: 'Unsaved changes' }).getByRole('button', { name: /Discard & switch/ }).click();
  expect((await openRequest).postDataJSON()).toMatchObject({ path: 'boris.json' });
  expect(saveRequests).toBe(0);
  await expect(page.getByRole('textbox', { name: 'Source for boris.json' })).toHaveValue('# Home\n');
  await expect(page.getByText('Saved on disk', { exact: true })).toBeVisible();
});

test('desktop viewports place Problems and Preview beside the editor without a deep page scroll (#463)', async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 900 });
  await installApi(page);
  const source = page.locator('#source');
  const problems = page.locator('#problems');
  const preview = page.locator('#preview');
  await expect(problems).toBeVisible();
  await expect(preview).toBeVisible();
  const sourceBox = await source.boundingBox();
  const problemsBox = await problems.boundingBox();
  const previewBox = await preview.boundingBox();
  expect(sourceBox).not.toBeNull();
  expect(problemsBox).not.toBeNull();
  expect(previewBox).not.toBeNull();
  // Files | Editor | Diagnostics+Preview: Problems and Preview open to the right of the editor.
  expect(problemsBox!.x).toBeGreaterThan(sourceBox!.x + sourceBox!.width - 1);
  expect(previewBox!.x).toBeGreaterThan(sourceBox!.x + sourceBox!.width - 1);
  // Neither pane starts below the fold (previously ~1244px / ~1772px on this viewport).
  expect(problemsBox!.y).toBeLessThan(900);
  expect(previewBox!.y).toBeLessThan(900);
});

test('Boris commands expose visible accessible names and distinct exit classes', async ({ page }) => {
  await installApi(page, {
    commands: {
      validate: commandResult('validate', { exit_code: 2, failure_class: 'usage' }),
      ir_build: commandResult('ir_build', { exit_code: 1, failure_class: 'content' }),
      html_build: commandResult('html_build', { exit_code: 3, failure_class: 'io' })
    }
  });
  for (const name of ['Validate project', 'Build diagnostics', 'Build HTML', 'Check graph', 'Run impact']) {
    await expect(page.getByRole('button', { name, exact: true })).toHaveText(name);
  }
  await expect(page.locator('#problems').getByRole('button', { name: 'Verify proof', exact: true })).toHaveText('Verify proof');
  await page.getByRole('button', { name: 'Build diagnostics', exact: true }).focus();
  await page.keyboard.press('Enter');
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Content or graph failure (exit 1)');
  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Usage or configuration failure (exit 2)');
  await page.getByRole('button', { name: 'Build HTML', exact: true }).focus();
  await page.keyboard.press('Enter');
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('I/O or system failure (exit 3)');
});

test('structured problems group, navigate by UTF-8 byte position, and copy a bounded packet', async ({ page }) => {
  let copied = '';
  await page.addInitScript(() => {
    Object.defineProperty(navigator, 'clipboard', {
      value: { writeText: async (value: string) => { (window as unknown as { copied: string }).copied = value; } }
    });
  });
  const packet = 'Boris diagnostic packet\ncode: EDUPLICATEID\nsource: index.md\nposition: 1:6';
  await installApi(page, {
    disk: '# Héllo\n',
    commands: {
      ir_build: commandResult('ir_build', {
        exit_code: 1, failure_class: 'content', report_version: '0.3.0',
        problems: [{
          severity: 'error', code: 'EDUPLICATEID', message: 'Duplicate id.', remediation: 'Choose a unique id.',
          source_path: 'index.md', line: 1, column: 6, id: 'home', origin: 'build_report',
          position_confidence: 'exact', packet
        }]
      })
    }
  });
  await page.getByRole('button', { name: 'Build diagnostics', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'index.md · error · EDUPLICATEID' })).toBeVisible();
  const go = page.getByRole('button', { name: 'Go to index.md line 1 column 6', exact: true });
  await expect(go).toHaveText('Go to index.md line 1 column 6');
  await go.focus();
  await page.keyboard.press('Enter');
  const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
  await expect(editor).toBeFocused();
  expect(await editor.evaluate(node => (node as HTMLTextAreaElement).selectionStart)).toBe(4);

  const copy = page.getByRole('button', { name: 'Copy packet for EDUPLICATEID at index.md', exact: true });
  await expect(copy).toHaveText('Copy packet for EDUPLICATEID at index.md');
  await copy.focus();
  await page.keyboard.press('Enter');
  copied = await page.evaluate(() => (window as unknown as { copied: string }).copied);
  expect(copied).toBe(packet);
  expect(copied.length).toBeLessThanOrEqual(4096);
  expect(copied).not.toContain('/Users/');
  await expect(copy).toHaveText('Copied!');
  await expect(copy).toHaveAttribute('aria-label', 'Copy packet for EDUPLICATEID at index.md');
});

test('daemon validate-state cycles refresh the problems surface without a manual command (#652)', async ({ page }) => {
  const validateState: Record<string, unknown> = { supported: true, state: 'success', cycle: 0, failure_class: 'success', problems_count: 0 };
  await installApi(page, {
    version: { compiler_id: 'boris/2026.12.3', supported: { validate_watch: true } },
    validateState,
    commandByCall: [
      commandResult('validate'),
      commandResult('validate', {
        exit_code: 1, failure_class: 'content',
        problems: [{
          severity: 'error', code: 'EFRONTMATTER', message: 'Unknown key.', remediation: 'Remove it.',
          source_path: 'index.md', line: 1, column: 1, id: null, origin: 'build_report',
          position_confidence: 'exact', packet: 'code: EFRONTMATTER'
        }]
      })
    ]
  });

  // The first state poll is the initial validate demand: the newest report
  // lands in the problems surface without opening the palette.
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Validation updated from the daemon: Success', { timeout: 10000 });

  // A later daemon cycle (a save triggered it) pushes the new report through.
  validateState.cycle = 1;
  validateState.failure_class = 'content';
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Validation updated from the daemon: Content or graph failure (exit 1)', { timeout: 10000 });
  await expect(page.getByText('Unknown key.', { exact: true })).toBeVisible();
  await expect(page.getByText('index.md · error · EFRONTMATTER', { exact: true })).toBeVisible();
});

test('a successful save fires an immediate cycle-aware validate refresh (#656)', async ({ page }) => {
  // The validate-state payload never advances its cycle, so the 1 s poller is
  // quiescent after the first tick: the only way the post-save failure below
  // can reach the problems surface is the save-triggered refresh (#656).
  const validateState: Record<string, unknown> = { supported: true, state: 'success', cycle: 0, failure_class: 'success', problems_count: 0 };
  await installApi(page, {
    version: { compiler_id: 'boris/2026.12.3', supported: { validate_watch: true } },
    validateState,
    commandByCall: [
      commandResult('validate'),
      commandResult('validate', {
        exit_code: 1, failure_class: 'content',
        problems: [{
          severity: 'error', code: 'EFRONTMATTER', message: 'Saved with a bad key.', remediation: 'Remove it.',
          source_path: 'index.md', line: 1, column: 1, id: null, origin: 'build_report',
          position_confidence: 'exact', packet: 'code: EFRONTMATTER'
        }]
      })
    ]
  });

  // The initial state poll is the first validate demand; the poller is then
  // quiescent (the cycle never advances).
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Validation updated from the daemon: Success', { timeout: 10000 });

  // Edit and save. The refresh fires on the 300 ms save debounce, without
  // waiting for the next poll tick or a manual command.
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Draft\n');
  await page.getByRole('button', { name: 'Save file', exact: true }).click();

  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Validation updated from the daemon: Content or graph failure (exit 1)', { timeout: 10000 });
  await expect(page.getByText('Saved with a bad key.', { exact: true })).toBeVisible();
  await expect(page.getByText('index.md · error · EFRONTMATTER', { exact: true })).toBeVisible();
});

test('a validation timeout stays unavailable until the daemon reports the next cycle (#1281)', async ({ page }) => {
  const validateState = { supported: true, state: 'success', cycle: 1, problems_count: 0 };
  await installApi(page, {
    version: { compiler_id: 'boris/2026.12.3', supported: { validate_watch: true } },
    validateState,
    commandByCall: [
      commandResult('validate'),
      commandResult('validate', {
        exit_code: null, failure_class: 'terminated', used_stderr_fallback: true,
        problems: [{
          severity: 'error', code: null, message: 'Timed out waiting for a new validation report.', remediation: '',
          source_path: null, line: null, column: null, id: null, origin: 'process',
          position_confidence: 'none', packet: 'Validation timeout'
        }]
      }),
      commandResult('validate')
    ]
  });
  const badge = page.locator('#problems .command-result');
  await expect(badge).toContainText('Success');
  validateState.state = 'running';
  await page.locator('#source-editor').fill('Changed');
  await page.getByRole('button', { name: 'Save file', exact: true }).click();
  await expect(badge).toContainText('Validation unavailable');
  await expect(page.getByRole('status', { name: 'Validation state' })).toContainText('Waiting for an updated validation report');
  await expect(page.locator('#problems')).not.toContainText('Process terminated');
  validateState.state = 'success';
  validateState.cycle++;
  await expect(badge).toContainText('Success');
  await expect(page.locator('#problems')).not.toContainText('Timed out');
});

test('one-shot validation follows repairs and ignores a late report from an older save (#1281)', async ({ page }) => {
  const broken = commandResult('validate', {
    exit_code: 1, failure_class: 'content',
    problems: [{
      severity: 'error', code: 'EREFERENCEMISSING', message: 'Missing cuttingz.', remediation: 'Use cuttings.',
      source_path: 'index.md', line: 1, column: 1, id: null, origin: 'build_report',
      position_confidence: 'exact', packet: 'code: EREFERENCEMISSING'
    }]
  });
  await installApi(page, { disk: '[[notes/cuttingz]]', commandByCall: [broken, commandResult('validate')] });
  const source = page.getByRole('textbox', { name: 'Source for content/index.md' });
  const save = page.getByRole('button', { name: 'Save file', exact: true });
  const status = page.getByRole('status', { name: 'Boris command status' });
  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  await expect(page.locator('#problems')).toContainText('Missing cuttingz.');
  await source.fill('[[notes/cuttings]]');
  await save.click();
  await expect(status).toContainText('Success');
  await expect(page.getByText('Missing cuttingz.', { exact: true })).toHaveCount(0);

  // A clean report is also obsolete on the next save. Hold the response
  // for that edit until Boris has answered for the subsequent repair.
  let release!: () => void;
  const held = new Promise<void>(resolve => { release = resolve; });
  await page.route('**/api/commands/run', async route => {
    await held;
    await route.fulfill({ json: broken });
  }, { times: 1 });
  const first = page.waitForRequest('**/api/commands/run');
  await source.fill('[[notes/cuttingz]]');
  await save.click();
  const pending = await first;
  await expect(page.locator('#problems .command-result')).toHaveCount(0);
  await source.fill('[[notes/cuttings]] again');
  await save.click();
  await expect(status).toContainText('Success');
  release();
  await (await pending.response())!.finished();
  await expect(status).toContainText('Success');
  await expect(page.locator('#problems')).not.toContainText('Missing cuttingz.');
});

test('a failed validation refresh never borrows a successful preview result (#1281)', async ({ page }) => {
  await installApi(page);
  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  await expect(page.locator('#problems .command-result')).toContainText('Success');
  await page.route('**/api/commands/run', route => route.abort());
  await page.locator('#source-editor').fill('[[notes/cuttingz]]');
  await page.getByRole('button', { name: 'Save file', exact: true }).click();
  await expect(page.locator('.preview-state')).toContainText('Preview is current');
  await expect(page.locator('#problems .command-status')).toContainText('Run Validate project');
  await expect(page.locator('#problems .command-result')).toHaveCount(0);
});

test('one-shot validation stays opt-in until the writer validates (#656)', async ({ page }) => {
  await installApi(page);
  const commands: Request[] = [];
  page.on('request', request => {
    if (request.url().endsWith('/api/commands/run')) commands.push(request);
  });

  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Draft\n');
  await page.getByRole('button', { name: 'Save file', exact: true }).click();
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Saved content/index.md.');

  // Allow the trailing debounce to fire before checking for unwanted commands.
  await page.waitForTimeout(1200);
  expect(commands).toHaveLength(0);
});

test('the problems pane names no-report-yet and the clean newest report (#658)', async ({ page }) => {
  const validateState: Record<string, unknown> = { supported: true, state: 'idle', cycle: 0, failure_class: null, problems_count: 0 };
  await installApi(page, {
    version: { compiler_id: 'boris/2026.12.3', supported: { validate_watch: true } },
    validateState
  });
  const notice = page.getByRole('status', { name: 'Problems notice' });

  // No completed cycle: the pane says the report does not exist yet, using
  // the daemon's own state rather than inventing one.
  await expect(notice).toHaveText('No validation report yet. Run Validate project to start the daemon.', { timeout: 10000 });
  validateState.state = 'running';
  await expect(notice).toHaveText('Waiting for the first validation cycle…', { timeout: 10000 });

  // The first completed cycle is clean: the pane names the report by its
  // cycle, and the generic command line is suppressed for validate.
  validateState.state = 'success';
  validateState.failure_class = 'success';
  validateState.cycle = 1;
  validateState.problems_count = 0;
  await expect(notice).toHaveText('No problems in the newest report (cycle 1).', { timeout: 10000 });
  await expect(page.getByText('No Boris diagnostics were reported by the last command.')).toHaveCount(0);

  // A dirty buffer earns the same saved-files caveat the problem list gets.
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Draft\n');
  await expect(page.getByText('Problems reflect saved files; the open buffer has unsaved changes.')).toBeVisible();
});

test('the one-shot pane names no-report-yet and keeps the clean command line (#658)', async ({ page }) => {
  await installApi(page);
  const notice = page.getByRole('status', { name: 'Problems notice' });

  await expect(notice).toHaveText('No validation report yet. Run Validate project to check the tree.', { timeout: 10000 });

  // A clean one-shot validate keeps the existing command-generic line; the
  // notice disappears because a report now exists.
  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Validate project finished: Success (exit 0).');
  await expect(notice).toHaveCount(0);
  await expect(page.getByText('No Boris diagnostics were reported by the last command.')).toBeVisible();
});

test('the clean-report notice never contradicts another command (#658)', async ({ page }) => {
  const validateState: Record<string, unknown> = { supported: true, state: 'success', cycle: 2, failure_class: 'success', problems_count: 0 };
  await installApi(page, {
    version: { compiler_id: 'boris/2026.12.3', supported: { validate_watch: true } },
    validateState,
    commands: { html_build: commandResult('html_build') }
  });
  const notice = page.getByRole('status', { name: 'Problems notice' });

  await expect(notice).toHaveText('No problems in the newest report (cycle 2).', { timeout: 10000 });

  // A clean non-validate command speaks for itself: the generic line returns
  // and the daemon's clean-validation notice steps aside. (The rail scrolls
  // internally at wide viewports and the pane content spills past its box at
  // the boundary, so scroll the rail to make the button fully hittable.)
  await page.locator('.workspace-rail').evaluate((el) => { el.scrollTop = el.scrollHeight; });
  await page.getByRole('button', { name: 'Build HTML', exact: true }).click();
  await expect(page.getByText('No Boris diagnostics were reported by the last command.')).toBeVisible();
  await expect(notice).toHaveCount(0);
});

test('a problem at the caret is marked possibly-stale when its region changed (#660)', async ({ page }) => {
  await installApi(page, {
    disk: '# Draft\n\n## Section\n\nMore.\n',
    commands: {
      validate: commandResult('validate', {
        exit_code: 1, failure_class: 'content',
        problems: [{
          severity: 'error', code: 'EFRONTMATTER', message: 'Section problem.', remediation: 'Remove it.',
          source_path: 'index.md', line: 3, column: 1, id: null, origin: 'build_report',
          position_confidence: 'exact', packet: 'code: EFRONTMATTER'
        }]
      })
    }
  });
  const staleNote = page.getByText('Possibly stale — the open buffer changed this region since the report.');

  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  await expect(page.getByText('Section problem.', { exact: true })).toBeVisible();
  await expect(staleNote).toHaveCount(0);

  // Rewrite the problem's own line and jump the caret onto it: the report
  // complaint about this region is now possibly stale, in the pane card and
  // the Source pane inline list (the same problem, two surfaces).
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Draft\n\n## Section edited\n\nMore.\n');
  await page.getByRole('button', { name: 'Go to index.md line 3 column 1: EFRONTMATTER', exact: true }).click();
  await expect(staleNote).toHaveCount(2);

  // Moving the caret off the region clears the mark; saving clears it too.
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).press('ArrowUp');
  await expect(staleNote).toHaveCount(0);
  await page.getByRole('button', { name: 'Go to index.md line 3 column 1: EFRONTMATTER', exact: true }).click();
  await expect(staleNote).toHaveCount(2);
  await page.getByRole('button', { name: 'Save file', exact: true }).click();
  await expect(staleNote).toHaveCount(0);
});

test('editing a different line never marks the problem, on the daemon path too (#660)', async ({ page }) => {
  const validateState: Record<string, unknown> = { supported: true, state: 'success', cycle: 1, failure_class: 'success', problems_count: 1 };
  await installApi(page, {
    disk: '# Draft\n\n## Section\n\nMore.\n',
    version: { compiler_id: 'boris/2026.12.3', supported: { validate_watch: true } },
    validateState,
    commands: {
      validate: commandResult('validate', {
        exit_code: 1, failure_class: 'content',
        problems: [{
          severity: 'error', code: 'EFRONTMATTER', message: 'Section problem.', remediation: 'Remove it.',
          source_path: 'index.md', line: 3, column: 1, id: null, origin: 'build_report',
          position_confidence: 'exact', packet: 'code: EFRONTMATTER'
        }]
      })
    }
  });
  const staleNote = page.getByText('Possibly stale — the open buffer changed this region since the report.');

  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  // The daemon poll pulls the failing report into the pane without a manual
  // command.
  await expect(page.getByText('Section problem.', { exact: true })).toBeVisible({ timeout: 10000 });

  // A change on a different line leaves the problem's own region intact: even
  // with the caret on the problem line, nothing is marked.
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Draft edited\n\n## Section\n\nMore.\n');
  await page.getByRole('button', { name: 'Go to index.md line 3 column 1: EFRONTMATTER', exact: true }).click();
  await expect(staleNote).toHaveCount(0);
});

test('deleting a line above marks the problem possibly-stale when line numbers drift (#662)', async ({ page }) => {
  // A20's own-line check compares the text at the same line number, so
  // deleting a line above shifts the report's position even when the text now
  // at the reported line is byte-identical (adjacent identical lines). Only
  // the #662 drift branch can mark this case.
  await installApi(page, {
    disk: '# Draft\n## Intro\n## Section\n## Section\n',
    commands: {
      validate: commandResult('validate', {
        exit_code: 1, failure_class: 'content',
        problems: [{
          severity: 'error', code: 'EFRONTMATTER', message: 'Section problem.', remediation: 'Remove it.',
          source_path: 'index.md', line: 3, column: 1, id: null, origin: 'build_report',
          position_confidence: 'exact', packet: 'code: EFRONTMATTER'
        }]
      })
    }
  });
  const staleNote = page.getByText('Possibly stale — the open buffer changed this region since the report.');

  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  await expect(page.getByText('Section problem.', { exact: true })).toBeVisible();
  await expect(staleNote).toHaveCount(0);

  // Delete the line above (`## Intro`): lines 3 and 4 are identical, so the
  // text now at the reported line 3 is unchanged and A20's own-line check
  // passes — only the line-count drift can flag the shifted position.
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Draft\n## Section\n## Section\n');
  await page.getByRole('button', { name: 'Go to index.md line 3 column 1: EFRONTMATTER', exact: true }).click();
  await expect(staleNote).toHaveCount(2);

  // Saving clears the mark as before.
  await page.getByRole('button', { name: 'Save file', exact: true }).click();
  await expect(staleNote).toHaveCount(0);
});

test('deleting a line below the problem never marks it (#662)', async ({ page }) => {
  await installApi(page, {
    disk: '# Draft\n## Intro\n## Section\nTail.\n',
    commands: {
      validate: commandResult('validate', {
        exit_code: 1, failure_class: 'content',
        problems: [{
          severity: 'error', code: 'EFRONTMATTER', message: 'Section problem.', remediation: 'Remove it.',
          source_path: 'index.md', line: 3, column: 1, id: null, origin: 'build_report',
          position_confidence: 'exact', packet: 'code: EFRONTMATTER'
        }]
      })
    }
  });
  const staleNote = page.getByText('Possibly stale — the open buffer changed this region since the report.');

  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  await expect(page.getByText('Section problem.', { exact: true })).toBeVisible();
  await expect(staleNote).toHaveCount(0);

  // Deleting a line below leaves the report's position intact: the first
  // divergence sits below the problem, so neither the own-line rule nor the
  // drift rule marks.
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Draft\n## Intro\n## Section\n');
  await page.getByRole('button', { name: 'Go to index.md line 3 column 1: EFRONTMATTER', exact: true }).click();
  await expect(staleNote).toHaveCount(0);
});

test('validation state line names idle, running, success, failed, and stale (#654)', async ({ page }) => {
  const validateState: Record<string, unknown> = { supported: true, state: 'idle', cycle: 0, failure_class: null, problems_count: 0 };
  await installApi(page, {
    version: { compiler_id: 'boris/2026.12.3', supported: { validate_watch: true } },
    validateState
  });
  const stateLine = page.getByRole('status', { name: 'Validation state' });

  await expect(stateLine).toHaveText('Validation is idle. Run Validate project to start the daemon.', { timeout: 10000 });
  validateState.state = 'running';
  await expect(stateLine).toHaveText('Validation is running the first cycle…', { timeout: 10000 });
  validateState.state = 'success';
  validateState.failure_class = 'success';
  await expect(stateLine).toHaveText('Validation passed (cycle 0).', { timeout: 10000 });
  validateState.state = 'failed';
  validateState.failure_class = 'content';
  validateState.problems_count = 2;
  await expect(stateLine).toHaveText('Validation failed — 2 problems (cycle 0).', { timeout: 10000 });
  validateState.state = 'stale';
  await expect(stateLine).toHaveText('Validation daemon is restarting with backoff.', { timeout: 10000 });
});

test('validation status line surfaces the live cycle and report age (#A22)', async ({ page }) => {
  const validateState: Record<string, unknown> = {
    supported: true, state: 'success', cycle: 4, failure_class: 'success', problems_count: 0,
    report_age_ms: 4200
  };
  await installApi(page, {
    version: { compiler_id: 'boris/2026.12.3', supported: { validate_watch: true } },
    validateState
  });
  const meta = page.locator('.validation-meta');

  await expect(meta).toHaveText('Cycle 4 · Report age: 4s', { timeout: 10000 });
  validateState.cycle = 5;
  validateState.report_age_ms = 61_000;
  await expect(meta).toHaveText('Cycle 5 · Report age: 1m 1s', { timeout: 10000 });

  validateState.state = 'running';
  validateState.report_age_ms = null;
  await expect(meta).toHaveText('Cycle 5 · Report age: —', { timeout: 10000 });
});

test('a dirty buffer names that problems reflect saved files (#654)', async ({ page }) => {
  await installApi(page, {
    commands: {
      validate: commandResult('validate', {
        exit_code: 1, failure_class: 'content',
        problems: [{
          severity: 'error', code: 'EFRONTMATTER', message: 'Unknown key.', remediation: 'Remove it.',
          source_path: 'index.md', line: 1, column: 1, id: null, origin: 'build_report',
          position_confidence: 'exact', packet: 'code: EFRONTMATTER'
        }]
      })
    }
  });

  // Without a daemon (the default host), no validation-state line appears.
  await expect(page.getByRole('status', { name: 'Validation state' })).toHaveCount(0);

  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  await expect(page.getByText('Unknown key.', { exact: true })).toBeVisible();
  await expect(page.getByText('Problems reflect saved files; the open buffer has unsaved changes.')).toBeHidden();

  // Editing without saving makes the shown problems stale relative to the buffer.
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Draft\n');
  await expect(page.getByText('Problems reflect saved files; the open buffer has unsaved changes.')).toBeVisible();

  // Saving clears the note: the buffer now matches what validation saw.
  await page.getByRole('button', { name: 'Save file', exact: true }).click();
  await expect(page.getByText('Problems reflect saved files; the open buffer has unsaved changes.')).toBeHidden();
});

test('stderr diagnostics are announced as best-effort and dirty buffers route commands through a resolution dialog', async ({ page }) => {
  await installApi(page, {
    commands: {
      validate: commandResult('validate', {
        exit_code: 1, failure_class: 'content', used_stderr_fallback: true,
        problems: [{
          severity: 'error', code: 'EFRONTMATTER', message: 'Unknown frontmatter key.', remediation: '',
          source_path: 'index.md', line: 2, column: 1, id: null, origin: 'stderr',
          position_confidence: 'best_effort', packet: 'code: EFRONTMATTER'
        }]
      })
    }
  });
  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  await expect(page.getByText(/stderr was used/)).toBeVisible();
  await expect(page.getByText('Best-effort source position', { exact: true })).toBeVisible();
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Dirty\n');
  await expect(page.getByText(/commands read repository files from disk/)).toBeVisible();
  // Dirty buffers no longer disable commands; running one asks how to resolve the buffer.
  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Unsaved changes' });
  await expect(dialog).toBeVisible();
  await expect(dialog.locator('p').first()).toContainText('Validate project');
  await dialog.getByRole('button', { name: /Discard & run/ }).click();
  await expect(dialog).toBeHidden();
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Content or graph failure (exit 1)');
  await expect(page.getByText(/stderr was used/)).toBeVisible();
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# Home\n');
});

test('running a Boris command while dirty offers Cancel and Save & run (#462)', async ({ page }) => {
  await installApi(page, { commands: { validate: commandResult('validate') } });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
  await editor.fill('# Draft\n');
  await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();

  const dialog = page.getByRole('dialog', { name: 'Unsaved changes' });
  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  await expect(dialog).toBeVisible();
  await expect(dialog.locator('p').first()).toContainText('Validate project');
  await dialog.getByRole('button', { name: /Cancel/ }).click();
  await expect(dialog).toBeHidden();
  await expect(editor).toHaveValue('# Draft\n');
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('No Boris command has run yet.');

  // Save & run persists the buffer, then runs the command.
  const saveRequest = page.waitForRequest('**/api/files/save');
  const commandRequest = page.waitForRequest('**/api/commands/run');
  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  await page.getByRole('dialog', { name: 'Unsaved changes' }).getByRole('button', { name: /Save & run/ }).click();
  expect((await saveRequest).postDataJSON()).toMatchObject({ path: 'content/index.md', content: '# Draft\n' });
  expect((await commandRequest).postDataJSON()).toMatchObject({ mode: 'validate' });
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Validate project finished: Success (exit 0).');
});

test('Alt+S in the resolution dialog saves and continues (#462)', async ({ page }) => {
  await installApi(page, { commands: { validate: commandResult('validate') } });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Draft\n');
  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Unsaved changes' });
  await expect(dialog).toBeVisible();
  await expect(dialog.getByRole('button', { name: /Save & run/ })).toContainText('Alt+S');
  await expect(dialog.getByRole('button', { name: /Discard & run/ })).toContainText('Alt+D');

  const saveRequest = page.waitForRequest('**/api/files/save');
  const commandRequest = page.waitForRequest('**/api/commands/run');
  await page.keyboard.press('Alt+S');
  expect((await saveRequest).postDataJSON()).toMatchObject({ path: 'content/index.md', content: '# Draft\n' });
  expect((await commandRequest).postDataJSON()).toMatchObject({ mode: 'validate' });
  await expect(dialog).toBeHidden();
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Validate project finished: Success (exit 0).');
});

test('Alt+D in the resolution dialog discards and continues (#462)', async ({ page }) => {
  await installApi(page, { commands: { validate: commandResult('validate') } });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Draft\n');
  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Unsaved changes' });
  await expect(dialog).toBeVisible();
  let saveRequests = 0;
  page.on('request', request => {
    if (request.url().includes('/api/files/save')) saveRequests += 1;
  });
  const commandRequest = page.waitForRequest('**/api/commands/run');
  await page.keyboard.press('Alt+D');
  expect((await commandRequest).postDataJSON()).toMatchObject({ mode: 'validate' });
  expect(saveRequests).toBe(0);
  await expect(dialog).toBeHidden();
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# Home\n');
});

test('rebuilding the preview while dirty offers Cancel and Discard & rebuild (#462)', async ({ page }) => {
  await installApi(page, {
    previewRebuilds: [{
      phase: 'success', generation: 2, exit_code: 0, used_stderr_fallback: false,
      message: 'Preview is current from a successful Boris incremental build.',
      preview_url: 'https://preview.invalid/?token=test'
    }]
  });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
  await editor.fill('# Draft\n');
  await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();

  const dialog = page.getByRole('dialog', { name: 'Unsaved changes' });
  await page.getByRole('button', { name: 'Rebuild preview', exact: true }).click();
  await expect(dialog).toBeVisible();
  await expect(dialog.getByRole('button', { name: /Save & rebuild/ })).toContainText('Save & rebuild');
  await dialog.getByRole('button', { name: /Cancel/ }).click();
  await expect(dialog).toBeHidden();
  await expect(editor).toHaveValue('# Draft\n');

  // Discard & rebuild drops the buffer without saving, then rebuilds.
  let saveRequests = 0;
  page.on('request', request => {
    if (request.url().includes('/api/files/save')) saveRequests += 1;
  });
  const rebuildRequest = page.waitForRequest('**/api/preview/rebuild');
  await page.getByRole('button', { name: 'Rebuild preview', exact: true }).click();
  await page.getByRole('dialog', { name: 'Unsaved changes' }).getByRole('button', { name: /Discard & rebuild/ }).click();
  await rebuildRequest;
  expect(saveRequests).toBe(0);
  await expect(page.locator('.preview-state')).toContainText('Preview is current');
  await expect(page.getByTitle('Boris site preview')).toHaveAttribute('src', /generation=2/);
});

test('saving while Watch owns output refreshes state without requesting a competing build', async ({ page }) => {
  await installApi(page, { previewState: {
    phase: 'stale', generation: 1, message: 'Rebuild to refresh.', watch_active: true,
    preview_url: 'https://preview.invalid/?token=test', routes: null
  } });
  await page.locator('#source-editor').fill('More writing');
  const requests: string[] = [];
  page.on('request', request => {
    if (request.url().includes('/api/preview/')) requests.push(new URL(request.url()).pathname);
  });
  await page.getByRole('button', { name: 'Save file', exact: true }).click();
  await expect.poll(() => requests).toEqual(['/api/preview/state']);
  await page.getByRole('button', { name: 'Preview this page' }).click();
  await expect(page.locator('.preview-state')).toContainText('stale');
  await expect(page.locator('#preview')).not.toContainText(/Rebuild to refresh|Rebuild Preview to locate/);
  await expect(page.getByRole('status', { name: 'Watch daemon active note' })).toContainText('Watch pane');
  await expect(page.getByRole('button', { name: 'Rebuild preview' })).toBeDisabled();
});

test('create, rename and delete refresh Preview and active validation without another save (#1281, #1282)', async ({ page }) => {
  const current = { phase: 'success', generation: 1, message: 'Preview is current.', preview_url: 'https://preview.invalid/?token=test' };
  await installApi(page, {
    previewState: current,
    previewRebuilds: [2, 3, 4].map(generation => ({ ...current, generation }))
  });
  const frame = page.getByTitle('Boris site preview');
  const reports: string[] = [];
  page.on('request', request => {
    if (request.url().endsWith('/api/commands/run')) reports.push(request.postDataJSON().mode);
  });
  await page.getByRole('button', { name: 'Validate project', exact: true }).click();
  await expect(page.locator('#problems .command-result')).toContainText('Success');
  await page.getByRole('button', { name: 'Create file', exact: true }).click();
  await page.getByRole('textbox', { name: 'New file path' }).fill('content/notes/trip.md');
  await page.keyboard.press('Enter');
  await expect(frame).toHaveAttribute('src', /generation=2/);
  await expect.poll(() => reports).toEqual(['validate', 'validate']);
  await page.getByRole('button', { name: 'Rename file', exact: true }).click();
  await page.getByRole('textbox', { name: 'New file path' }).fill('content/notes/kyoto.md');
  await page.keyboard.press('Enter');
  await expect(frame).toHaveAttribute('src', /generation=3/);
  await expect.poll(() => reports).toEqual(['validate', 'validate', 'validate']);
  await page.getByRole('button', { name: 'Delete file', exact: true }).click();
  await page.getByRole('dialog', { name: 'Delete file' }).getByRole('button', { name: /Delete content/ }).click();
  await expect(frame).toHaveAttribute('src', /generation=4/);
  await expect.poll(() => reports).toEqual(['validate', 'validate', 'validate', 'validate']);
});

test('a late preview success cannot hide a failed rename rebuild (#1282)', async ({ page }) => {
  const current = { phase: 'success', generation: 1, message: 'Preview is current.', preview_url: 'https://preview.invalid/?token=test' };
  await installApi(page, {
    previewState: current,
    previewRebuilds: [{ ...current, phase: 'stale', stale_reason: 'failed_rebuild', message: 'Missing link after rename.' }]
  });
  let release!: () => void;
  const held = new Promise<void>(resolve => { release = resolve; });
  await page.route('**/api/preview/rebuild', async route => {
    await held;
    await route.fulfill({ json: current });
  }, { times: 1 });
  const first = page.waitForRequest('**/api/preview/rebuild');
  await page.getByRole('button', { name: 'Rebuild preview', exact: true }).click();
  const pending = await first;
  await page.getByRole('button', { name: 'Rename file', exact: true }).click();
  await page.getByRole('textbox', { name: 'New file path' }).fill('content/notes/kyoto.md');
  await page.keyboard.press('Enter');
  await expect(page.locator('.preview-state')).toContainText('Missing link after rename.');
  release();
  await (await pending.response())!.finished();
  await expect(page.locator('.preview-state')).toContainText('stale:');
  await expect(page.getByTitle('Boris site preview')).toHaveAttribute('src', /generation=1/);
});

test('a failed rename leaves Preview alone, but a saved rename with an unreachable host is stale (#1282)', async ({ page }) => {
  await installApi(page, {
    previewState: { phase: 'success', generation: 1, message: 'Preview is current.', preview_url: 'https://preview.invalid/?token=test' }
  });
  const state = page.locator('.preview-state');
  await expect(state).toContainText('Preview is current');
  await page.route('**/api/files/rename', route => route.fulfill({ status: 409, json: { error: 'path_already_exists' } }), { times: 1 });
  await page.route('**/api/preview/rebuild', route => route.abort());
  await page.route('**/api/preview/state', route => route.abort());
  await page.getByRole('button', { name: 'Rename file', exact: true }).click();
  const field = page.getByRole('textbox', { name: 'New file path' });
  await field.fill('content/taken.md');
  await field.press('Enter');
  await expect(page.getByRole('dialog')).toContainText('a file already exists');
  await expect(state).toContainText('Preview is current');
  await field.fill('content/kyoto.md');
  await field.press('Enter');
  await expect(state).toContainText('stale:');
  await expect(state).toContainText('Preview host failed');
});

test('a host-failed rebuild re-reads preview state instead of sticking on running (#1073)', async ({ page }) => {
  await installApi(page);
  // A rebuild that fails at the host layer (any non-OK response that is not
  // the watch_daemon_active refusal) must not leave the optimistic 'running'
  // phase behind: the shell re-reads /api/preview/state and the Rebuild
  // preview action stays usable.
  await page.route('**/api/preview/rebuild', route => route.fulfill({
    status: 500, contentType: 'application/json', body: JSON.stringify({ error: 'io_error' })
  }));
  await page.getByRole('button', { name: 'Rebuild preview', exact: true }).click();
  const previewState = page.locator('.preview-state');
  await expect(previewState).toContainText('Preview host failed: io_error');
  await expect(previewState).toContainText('idle:');
  await expect(previewState).not.toContainText('running');
  await expect(page.getByRole('button', { name: 'Rebuild preview', exact: true })).toBeEnabled();
});

test('switching completion category focuses the filter (#615)', async ({ page }) => {
  await installApi(page, { disk: '' });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  const category = page.getByRole('combobox', { name: 'Completion category', exact: true });
  await expect(page.getByRole('combobox', { name: 'Filter frontmatter key', exact: true })).not.toBeFocused();
  await category.selectOption('status');
  await expect(page.getByRole('combobox', { name: 'Filter status', exact: true })).toBeFocused();
});

test('schema and graph completion are an ARIA combobox operable by keyboard and visible names', async ({ page }) => {
  await installApi(page, { disk: '' });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'Boris authoring hints' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Refresh Boris suggestions', exact: true })).toHaveText('Refresh Boris suggestions');
  await expect(page.getByRole('button', { name: 'Insert selected completion', exact: true })).toHaveText('Insert selected completion');

  const filter = page.getByRole('combobox', { name: 'Filter frontmatter key', exact: true });
  await expect(filter).toHaveAttribute('aria-autocomplete', 'list');
  await filter.fill('sta');
  await filter.press('Enter');
  const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
  await expect(editor).toHaveValue('status: ');

  await page.getByRole('combobox', { name: 'Completion category', exact: true }).selectOption('status');
  const statusFilter = page.getByRole('combobox', { name: 'Filter status', exact: true });
  await statusFilter.fill('dra');
  await statusFilter.press('Enter');
  await expect(editor).toHaveValue('status: draft');
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Inserted draft from Boris authoring vocabulary');
});

test('clicking a completion option selects without inserting; the insert action inserts exactly one token (#446)', async ({ page }) => {
  await installApi(page, { disk: '' });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
  await expect(editor).toHaveValue('');
  await page.getByRole('combobox', { name: 'Completion category', exact: true }).selectOption('wiki_link');
  const wiki = page.getByRole('combobox', { name: 'Filter wiki link', exact: true });
  await wiki.fill('guides');
  const listbox = page.getByRole('listbox', { name: 'Boris completion suggestions', exact: true });
  const option = listbox.getByRole('option', { name: 'guides/intro; Introduction', exact: true });
  await option.click();
  await expect(option).toHaveAttribute('aria-selected', 'true');
  await expect(editor).toHaveValue('');
  await page.getByRole('button', { name: 'Insert selected completion', exact: true }).click();
  await expect(editor).toHaveValue('[[guides/intro]]');
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Inserted guides/intro from Boris authoring vocabulary');
  await editor.focus();
  await page.keyboard.press('Control+z');
  await expect(editor).toHaveValue('');
});

test('keyboard selection in the completion combobox inserts only the selected token once (#446)', async ({ page }) => {
  await installApi(page, {
    disk: '',
    authoring: [authoringPayload(true, [
      { id: 'guides/intro', title: 'Introduction', parent: null, role: 'trunk', status: 'published', tags: ['guide'], relations: [] },
      { id: 'guides/advanced', title: 'Advanced guides', parent: null, role: 'trunk', status: 'published', tags: ['guide'], relations: [] }
    ])]
  });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
  await page.getByRole('combobox', { name: 'Completion category', exact: true }).selectOption('wiki_link');
  const wiki = page.getByRole('combobox', { name: 'Filter wiki link', exact: true });
  await wiki.fill('guides');
  const listbox = page.getByRole('listbox', { name: 'Boris completion suggestions' });
  const first = listbox.getByRole('option', { name: /guides\/intro/ });
  await expect(first).toHaveAttribute('aria-selected', 'true');
  await expect(editor).toHaveValue('');
  await wiki.press('ArrowDown');
  const second = listbox.getByRole('option', { name: /guides\/advanced/ });
  await expect(second).toHaveAttribute('aria-selected', 'true');
  await expect(first).not.toHaveAttribute('aria-selected', 'true');
  await expect(editor).toHaveValue('');
  await wiki.press('Enter');
  await expect(editor).toHaveValue('[[guides/advanced]]');
  await editor.focus();
  await page.keyboard.press('Control+z');
  await expect(editor).toHaveValue('');
});

test('completion categories match Boris artifacts and refresh after a successful graph build', async ({ page }) => {
  await installApi(page, {
    disk: '',
    authoring: [authoringPayload(false), authoringPayload(true)],
    commands: { ir_build: commandResult('ir_build') }
  });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await expect(page.getByText('Frontmatter schema ready. Build diagnostics to create graph completion data.')).toBeVisible();
  await page.getByRole('button', { name: 'Build diagnostics', exact: true }).click();
  await expect(page.getByText('Boris completion index ready from boris/2026.12.3.')).toBeVisible();
  await page.getByRole('combobox', { name: 'Completion category', exact: true }).selectOption('wiki_link');
  const wiki = page.getByRole('combobox', { name: 'Filter wiki link', exact: true });
  await wiki.fill('guides');
  const listbox = page.getByRole('listbox', { name: 'Boris completion suggestions' });
  await expect(listbox.getByRole('option', { name: /guides\/intro/ })).toBeVisible();
  await wiki.press('Enter');
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('[[guides/intro]]');
});

test('the completion combobox shows arrow, Enter, and Esc key hints (#462)', async ({ page }) => {
  await installApi(page, { disk: '' });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  const filter = page.getByRole('combobox', { name: 'Filter frontmatter key', exact: true });
  const hint = page.locator('.combobox-wrap .key-hint');
  await expect(hint).toBeVisible();
  await expect(hint).toContainText('navigate');
  await expect(hint).toContainText('insert');
  await expect(hint).toContainText('close');
  await expect(hint).toContainText('↑');
  await filter.focus();
  const listbox = page.getByRole('listbox', { name: 'Boris completion suggestions' });
  await expect(listbox).toBeVisible();
  await expect(filter).toHaveAttribute('aria-expanded', 'true');
  await filter.press('Escape');
  await expect(listbox).toBeHidden();
  await expect(filter).toHaveAttribute('aria-expanded', 'false');
});

test('Esc closes the completion list without clearing the filter (#462)', async ({ page }) => {
  await installApi(page, { disk: '' });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  const filter = page.getByRole('combobox', { name: 'Filter frontmatter key', exact: true });
  await filter.fill('sta');
  const listbox = page.getByRole('listbox', { name: 'Boris completion suggestions' });
  await expect(listbox).toBeVisible();
  await expect(listbox.getByRole('option', { name: /status/ }).first()).toBeVisible();
  await filter.press('Escape');
  await expect(listbox).toBeHidden();
  await expect(filter).toHaveValue('sta');
  // Refocusing (after moving focus away) reopens the filtered list, and Enter still inserts.
  await page.getByRole('button', { name: 'Insert selected completion', exact: true }).focus();
  await filter.focus();
  await expect(listbox).toBeVisible();
  await expect(listbox.getByRole('option', { name: /status/ }).first()).toBeVisible();
  await filter.press('Enter');
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('status: ');
});

test('the recovery banner shows a Tab + Enter key hint for its actions (#462)', async ({ page }) => {
  await installApi(page, {
    recovery: [{ path: 'content/index.md', content: '# Recovered draft\n', fingerprint: 'a'.repeat(64) }]
  });
  const recovery = page.getByRole('complementary', { name: 'Recovered unsaved work' });
  await expect(recovery).toBeVisible();
  const hint = recovery.locator('.key-hint');
  await expect(hint).toBeVisible();
  await expect(hint).toContainText('Tab');
  await expect(hint).toContainText('Enter');
});

test('Ctrl+K opens the command palette; filtering and arrows select a file to open (#462)', async ({ page }) => {
  await installApi(page);
  await page.keyboard.press('Control+K');
  const palette = page.getByRole('dialog', { name: 'Commands' });
  await expect(palette).toBeVisible();
  const input = palette.getByRole('combobox', { name: 'Filter commands' });
  await expect(input).toBeFocused();

  await input.fill('open');
  const listbox = palette.getByRole('listbox', { name: 'Boris commands' });
  const openOptions = listbox.getByRole('option', { name: /Open file/ });
  await expect(openOptions).toHaveCount(2);
  await expect(openOptions.first()).toHaveAttribute('aria-selected', 'true');
  await input.press('ArrowDown');
  await expect(openOptions.nth(1)).toHaveAttribute('aria-selected', 'true');
  await input.press('Enter');
  await expect(palette).toBeHidden();
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();
});

test('the command palette reuses the file dialogs and Esc closes it (#462)', async ({ page }) => {
  await installApi(page);
  await page.keyboard.press('Control+K');
  const palette = page.getByRole('dialog', { name: 'Commands' });
  await expect(palette).toBeVisible();
  const input = palette.getByRole('combobox', { name: 'Filter commands' });

  // The first command (Create file) executes the existing create dialog.
  await input.press('Enter');
  const create = page.getByRole('dialog', { name: 'Create file' });
  await expect(create).toBeVisible();
  await expect(palette).toBeHidden();
  await page.keyboard.press('Escape');
  await expect(create).toBeHidden();

  // Esc closes the palette directly.
  await page.keyboard.press('Control+K');
  await expect(palette).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(palette).toBeHidden();
});

test('the command palette disables guarded actions while dirty and opens files through the resolution dialog (#462)', async ({ page }) => {
  await installApi(page);
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Draft\n');
  await page.keyboard.press('Control+K');
  const palette = page.getByRole('dialog', { name: 'Commands' });
  const listbox = palette.getByRole('listbox', { name: 'Boris commands' });
  const options = listbox.locator('[role="option"]');
  await expect(options.filter({ hasText: 'Create file' })).toHaveAttribute('aria-disabled', 'true');
  await expect(options.filter({ hasText: 'Rename file' })).toHaveAttribute('aria-disabled', 'true');
  await expect(options.filter({ hasText: 'Delete file' })).toHaveAttribute('aria-disabled', 'true');
  await expect(options.filter({ hasText: 'Open file' }).first()).toHaveAttribute('aria-disabled', 'false');

  // Open entries stay usable: Enter on the selected entry asks how to resolve the buffer.
  const input = palette.getByRole('combobox', { name: 'Filter commands' });
  await input.fill('open');
  await input.press('Enter');
  const resolution = page.getByRole('dialog', { name: 'Unsaved changes' });
  await expect(resolution).toBeVisible();
  await expect(resolution.getByRole('button', { name: /Save & switch/ })).toBeVisible();
  await resolution.getByRole('button', { name: /Cancel/ }).click();
  await expect(resolution).toBeHidden();
});

test('the Ctrl+K palette runs Boris commands (#462)', async ({ page }) => {
  await installApi(page, {
    commands: { validate: commandResult('validate', { exit_code: 2, failure_class: 'usage' }) }
  });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.keyboard.press('Control+K');
  const palette = page.getByRole('dialog', { name: 'Commands' });
  const input = palette.getByRole('combobox', { name: 'Filter commands' });
  await input.fill('validate');
  const commandRequest = page.waitForRequest('**/api/commands/run');
  await input.press('Enter');
  expect((await commandRequest).postDataJSON()).toMatchObject({ mode: 'validate' });
  await expect(palette).toBeHidden();
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Usage or configuration failure (exit 2)');
});

test('the Ctrl+K palette saves the dirty buffer (#462)', async ({ page }) => {
  await installApi(page);
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Draft\n');
  await page.keyboard.press('Control+K');
  const palette = page.getByRole('dialog', { name: 'Commands' });
  const input = palette.getByRole('combobox', { name: 'Filter commands' });
  await input.fill('save');
  const saveRequest = page.waitForRequest('**/api/files/save');
  await input.press('Enter');
  expect((await saveRequest).postDataJSON()).toMatchObject({ path: 'content/index.md', content: '# Draft\n' });
  await expect(palette).toBeHidden();
  await expect(page.getByText('Saved on disk', { exact: true })).toBeVisible();
});

test('the Ctrl+K palette focuses the Source pane editor (#462)', async ({ page }) => {
  await installApi(page);
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.keyboard.press('Control+K');
  const palette = page.getByRole('dialog', { name: 'Commands' });
  const input = palette.getByRole('combobox', { name: 'Filter commands' });
  await input.fill('focus source');
  await input.press('Enter');
  await expect(palette).toBeHidden();
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeFocused();
});

test('the palette marks editor commands by their enabled state (#462)', async ({ page }) => {
  await installApi(page);
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.keyboard.press('Control+K');
  const palette = page.getByRole('dialog', { name: 'Commands' });
  const options = palette.locator('[role="option"]');
  await expect(options.filter({ hasText: 'Save file' })).toHaveAttribute('aria-disabled', 'true');
  await expect(options.filter({ hasText: 'Validate project' })).toHaveAttribute('aria-disabled', 'false');
  await expect(options.filter({ hasText: 'Rebuild preview' })).toHaveAttribute('aria-disabled', 'false');
  await expect(options.filter({ hasText: 'Focus source pane' })).toHaveAttribute('aria-disabled', 'false');
});

test('explicit save rebuilds and reloads the real-output preview by keyboard', async ({ page }) => {
  await installApi(page);
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Saved preview\n');
  const rebuild = page.waitForRequest('**/api/preview/rebuild');
  await page.getByRole('button', { name: 'Save file', exact: true }).focus();
  await page.keyboard.press('Enter');
  await rebuild;
  await expect(page.locator('.preview-state')).toContainText('Preview is current');
  await expect(page.getByTitle('Boris site preview')).toHaveAttribute('src', /generation=1/);
  await expect(page.getByRole('link', { name: 'Open preview in new tab', exact: true })).toHaveText('Open preview in new tab');
});

test('failed rebuild keeps last output and labels it stale with stderr fallback', async ({ page }) => {
  await installApi(page, {
    previewRebuilds: [{
      phase: 'stale', generation: 7, exit_code: 1, used_stderr_fallback: true,
      message: 'error: EFRONTMATTER: index.md:1:1: invalid field; last valid output is stale.',
      preview_url: 'https://preview.invalid/?token=test'
    }]
  });
  const rebuild = page.getByRole('button', { name: 'Rebuild preview', exact: true });
  await expect(rebuild).toHaveText('Rebuild preview');
  await rebuild.focus();
  await page.keyboard.press('Enter');
  await expect(page.locator('.preview-state')).toContainText('last valid output is stale');
  await expect(page.getByText(/bounded Boris stderr/)).toBeVisible();
  await expect(page.getByTitle('Boris site preview')).toHaveAttribute('src', /generation=7/);
});

test.describe('keyboard hints conformance sweep (#462)', () => {
  test('resolution dialog: Esc cancels and Alt+S / Alt+D resolve a file switch', async ({ page }) => {
    await installApi(page);
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
    await editor.fill('# Draft\n');
    await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();

    // Esc cancels: dialog closes, buffer and file stay put.
    const dialog = page.getByRole('dialog', { name: 'Unsaved changes' });
    await page.getByRole('button', { name: 'boris.json', exact: true }).click();
    await expect(dialog).toBeVisible();
    await expect(dialog.getByRole('button', { name: /Save & switch/ })).toContainText('Alt+S');
    await expect(dialog.getByRole('button', { name: /Discard & switch/ })).toContainText('Alt+D');
    await page.keyboard.press('Escape');
    await expect(dialog).toBeHidden();
    await expect(editor).toHaveValue('# Draft\n');
    await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();

    // Alt+S saves the buffer, then switches.
    const saveRequest = page.waitForRequest('**/api/files/save');
    const openRequest = page.waitForRequest('**/api/files/open');
    await page.getByRole('button', { name: 'boris.json', exact: true }).click();
    await page.keyboard.press('Alt+S');
    expect((await saveRequest).postDataJSON()).toMatchObject({ path: 'content/index.md', content: '# Draft\n' });
    expect((await openRequest).postDataJSON()).toMatchObject({ path: 'boris.json' });
    await expect(page.getByRole('textbox', { name: 'Source for boris.json' })).toBeVisible();

    // Alt+D discards the new buffer without saving, then switches back.
    const jsonEditor = page.getByRole('textbox', { name: 'Source for boris.json' });
    await jsonEditor.fill('# JSON draft\n');
    await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();
    let saveRequests = 0;
    page.on('request', request => {
      if (request.url().includes('/api/files/save')) saveRequests += 1;
    });
    const backRequest = page.waitForRequest('**/api/files/open');
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    await page.keyboard.press('Alt+D');
    expect((await backRequest).postDataJSON()).toMatchObject({ path: 'content/index.md' });
    expect(saveRequests).toBe(0);
    await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();
  });

  test('create and rename dialogs: Enter submits and Esc cancels', async ({ page }) => {
    await installApi(page);
    let createRequests = 0;
    let renameRequests = 0;
    page.on('request', request => {
      if (request.url().includes('/api/files/create')) createRequests += 1;
      if (request.url().includes('/api/files/rename')) renameRequests += 1;
    });

    const create = page.getByRole('dialog', { name: 'Create file' });
    await page.getByRole('button', { name: 'Create file', exact: true }).click();
    await expect(create).toBeVisible();
    await expect(create.getByRole('button', { name: /Create file/ })).toContainText('Enter');
    await expect(create.getByRole('button', { name: /Cancel/ })).toContainText('Esc');
    await create.getByRole('textbox', { name: 'New file path' }).fill('content/posts/sweep.md');
    await page.keyboard.press('Enter');
    await expect(create).toBeHidden();
    expect(createRequests).toBe(1);
    await page.getByRole('button', { name: 'Create file', exact: true }).click();
    await page.keyboard.press('Escape');
    await expect(create).toBeHidden();
    expect(createRequests).toBe(1);

    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    const rename = page.getByRole('dialog', { name: 'Rename file' });
    await page.getByRole('button', { name: 'Rename file', exact: true }).click();
    await expect(rename).toBeVisible();
    await expect(rename.getByRole('button', { name: /Rename file/ })).toContainText('Enter');
    await expect(rename.getByRole('button', { name: /Cancel/ })).toContainText('Esc');
    await rename.getByRole('textbox', { name: 'New file path' }).fill('content/posts/sweep-renamed.md');
    await page.keyboard.press('Enter');
    await expect(rename).toBeHidden();
    expect(renameRequests).toBe(1);
    await page.getByRole('button', { name: 'Rename file', exact: true }).click();
    await page.keyboard.press('Escape');
    await expect(rename).toBeHidden();
    expect(renameRequests).toBe(1);
  });

  test('delete dialog: Enter confirms and Esc cancels', async ({ page }) => {
    await installApi(page);
    let deleteRequests = 0;
    page.on('request', request => {
      if (request.url().includes('/api/files/delete')) deleteRequests += 1;
    });
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    const dialog = page.getByRole('dialog', { name: 'Delete file' });
    await page.getByRole('button', { name: 'Delete file', exact: true }).click();
    await expect(dialog).toBeVisible();
    const confirm = dialog.getByRole('button', { name: /Delete content\/index\.md/ });
    await expect(confirm).toContainText('Enter');
    await expect(dialog.getByRole('button', { name: /Cancel/ })).toContainText('Esc');
    await expect(confirm).toBeFocused();
    await page.keyboard.press('Escape');
    await expect(dialog).toBeHidden();
    expect(deleteRequests).toBe(0);
    await page.getByRole('button', { name: 'Delete file', exact: true }).click();
    await expect(confirm).toBeFocused();
    const deleteRequest = page.waitForRequest('**/api/files/delete');
    await page.keyboard.press('Enter');
    expect((await deleteRequest).postDataJSON()).toMatchObject({ path: 'content/index.md', confirmed: true });
    await expect(dialog).toBeHidden();
    expect(deleteRequests).toBe(1);
  });

  test('reopen contract: closing each dialog via Esc or pointer resets state and fires no stale requests', async ({ page }) => {
    await installApi(page);
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();

    type ReopenCase = {
      name: string;
      mock: MockOptions;
      staleRequest: RegExp;
      // Matching requests the close→reopen window may legitimately fire: 0 for triggerless
      // reopens, 1 for the conflict dialogs whose only reopen path is pressing Save again.
      expectedRequests: number;
      open: (page: Page) => Promise<void>;
      prime?: (page: Page) => Promise<void>;
      // The pointer close for surfaces with a Cancel/Keep-editing affordance.
      // After close, focus must return to the control that opened the dialog (#525).
      pointerClose?: (page: Page) => Promise<void>;
      reopen: (page: Page) => Promise<void>;
      assertAfterClose: (page: Page) => Promise<void>;
      assertReset: (page: Page) => Promise<void>;
    };

    let paletteTotal = 0;

    const surfaces: ReopenCase[] = [
      {
        name: 'create dialog',
        mock: {},
        staleRequest: /\/api\/files\/create/,
        expectedRequests: 0,
        open: async page => { await page.getByRole('button', { name: 'Create file', exact: true }).click(); },
        prime: async page => {
          await page.getByRole('dialog', { name: 'Create file' })
            .getByRole('textbox', { name: 'New file path' }).fill('content/posts/');
        },
        pointerClose: async page => { await page.getByRole('dialog', { name: 'Create file' }).getByRole('button', { name: /Cancel/ }).click(); },
        reopen: async page => { await page.getByRole('button', { name: 'Create file', exact: true }).click(); },
        assertAfterClose: async page => {
          await expect(page.getByRole('dialog', { name: 'Create file' })).toBeHidden();
          await expect(page.getByRole('button', { name: 'Create file', exact: true })).toBeFocused();
        },
        assertReset: async page => {
          const input = page.getByRole('dialog', { name: 'Create file' }).getByRole('textbox', { name: 'New file path' });
          await expect(input).toHaveValue('content/new-page.md');
          await expect(input).toBeFocused();
        }
      },
      {
        name: 'rename dialog',
        mock: {},
        staleRequest: /\/api\/files\/rename/,
        expectedRequests: 0,
        open: async page => { await page.getByRole('button', { name: 'Rename file', exact: true }).click(); },
        prime: async page => {
          await page.getByRole('dialog', { name: 'Rename file' })
            .getByRole('textbox', { name: 'New file path' }).fill('content/posts/renamed.md');
        },
        pointerClose: async page => { await page.getByRole('dialog', { name: 'Rename file' }).getByRole('button', { name: /Cancel/ }).click(); },
        reopen: async page => { await page.getByRole('button', { name: 'Rename file', exact: true }).click(); },
        assertAfterClose: async page => {
          await expect(page.getByRole('dialog', { name: 'Rename file' })).toBeHidden();
          await expect(page.getByRole('button', { name: 'Rename file', exact: true })).toBeFocused();
        },
        assertReset: async page => {
          const input = page.getByRole('dialog', { name: 'Rename file' }).getByRole('textbox', { name: 'New file path' });
          await expect(input).toHaveValue('content/index.md');
          await expect(input).toBeFocused();
        }
      },
      {
        name: 'delete dialog',
        mock: {},
        staleRequest: /\/api\/files\/delete/,
        expectedRequests: 0,
        open: async page => { await page.getByRole('button', { name: 'Delete file', exact: true }).click(); },
        prime: async page => {
          await expect(page.getByRole('dialog', { name: 'Delete file' }).getByRole('button', { name: /Delete content\/index\.md/ })).toBeFocused();
        },
        pointerClose: async page => { await page.getByRole('dialog', { name: 'Delete file' }).getByRole('button', { name: /Cancel/ }).click(); },
        reopen: async page => { await page.getByRole('button', { name: 'Delete file', exact: true }).click(); },
        assertAfterClose: async page => {
          await expect(page.getByRole('dialog', { name: 'Delete file' })).toBeHidden();
          await expect(page.getByRole('button', { name: 'Delete file', exact: true })).toBeFocused();
        },
        assertReset: async page => {
          await expect(page.getByRole('dialog', { name: 'Delete file' }).getByRole('button', { name: /Delete content\/index\.md/ })).toBeFocused();
        }
      },
      {
        name: 'command palette',
        mock: {},
        staleRequest: /\/api\/files\/(create|rename|delete|save|open)/,
        expectedRequests: 0,
        open: async page => {
          await page.getByRole('button', { name: 'Create file', exact: true }).focus();
          await page.keyboard.press('Control+K');
        },
        prime: async page => {
          const dialog = page.getByRole('dialog', { name: 'Commands' });
          paletteTotal = await dialog.getByRole('listbox', { name: 'Boris commands' }).getByRole('option').count();
          await dialog.getByRole('combobox', { name: 'Filter commands' }).fill('open');
          await expect(dialog.getByRole('listbox', { name: 'Boris commands' }).getByRole('option')).toHaveCount(2);
        },
        pointerClose: async page => { await page.getByRole('dialog', { name: 'Commands' }).getByRole('button', { name: /Cancel/ }).click(); },
        reopen: async page => { await page.keyboard.press('Control+K'); },
        assertAfterClose: async page => {
          await expect(page.getByRole('dialog', { name: 'Commands' })).toBeHidden();
          await expect(page.getByRole('button', { name: 'Create file', exact: true })).toBeFocused();
        },
        assertReset: async page => {
          const dialog = page.getByRole('dialog', { name: 'Commands' });
          const input = dialog.getByRole('combobox', { name: 'Filter commands' });
          await expect(input).toHaveValue('');
          await expect(input).toBeFocused();
          const options = dialog.getByRole('listbox', { name: 'Boris commands' }).getByRole('option');
          await expect(options).toHaveCount(paletteTotal);
          await expect(options.first()).toHaveAttribute('aria-selected', 'true');
        }
      },
      {
        name: 'resolution dialog',
        mock: {},
        staleRequest: /\/api\/files\/(save|open)/,
        expectedRequests: 0,
        open: async page => {
          await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Draft\n');
          await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();
          await page.getByRole('button', { name: 'boris.json', exact: true }).click();
          await expect(page.getByRole('dialog', { name: 'Unsaved changes' })).toBeVisible();
        },
        pointerClose: async page => { await page.getByRole('dialog', { name: 'Unsaved changes' }).getByRole('button', { name: /Cancel/ }).click(); },
        reopen: async page => { await page.getByRole('button', { name: 'boris.json', exact: true }).click(); },
        assertAfterClose: async page => {
          await expect(page.getByRole('dialog', { name: 'Unsaved changes' })).toBeHidden();
          await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# Draft\n');
          await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();
          await expect(page.getByRole('button', { name: 'boris.json', exact: true })).toBeFocused();
        },
        assertReset: async page => {
          const dialog = page.getByRole('dialog', { name: 'Unsaved changes' });
          await expect(dialog).toBeVisible();
          await expect(dialog).toContainText('Save or discard the changes before opening boris.json?');
        }
      },
      {
        name: 'conflict dialog (external changes)',
        mock: { saveConflict: true },
        staleRequest: /\/api\/files\/save/,
        expectedRequests: 1,
        open: async page => {
          await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Mine\n');
          await page.getByRole('button', { name: 'Save file', exact: true }).click();
          await expect(page.getByRole('dialog', { name: 'External changes detected' })).toBeVisible();
        },
        prime: async page => {
          await expect(page.getByRole('dialog', { name: 'External changes detected' }).getByRole('button', { name: /Replace disk version/ })).toBeFocused();
        },
        pointerClose: async page => { await page.getByRole('dialog', { name: 'External changes detected' }).getByRole('button', { name: /Keep editing/ }).click(); },
        reopen: async page => { await page.getByRole('button', { name: 'Save file', exact: true }).click(); },
        assertAfterClose: async page => {
          await expect(page.getByRole('dialog', { name: 'External changes detected' })).toBeHidden();
          await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# Mine\n');
          await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();
          await expect(page.getByRole('button', { name: 'Save file', exact: true })).toBeFocused();
        },
        assertReset: async page => {
          const dialog = page.getByRole('dialog', { name: 'External changes detected' });
          await expect(dialog).toBeVisible();
          await expect(dialog.getByRole('button', { name: /Replace disk version/ })).toBeFocused();
          await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# Mine\n');
        }
      },
      {
        name: 'deleted-file conflict dialog',
        mock: { saveDeleted: true },
        staleRequest: /\/api\/files\/save/,
        expectedRequests: 1,
        open: async page => {
          await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Mine\n');
          await page.getByRole('button', { name: 'Save file', exact: true }).click();
          await expect(page.getByRole('dialog', { name: 'File deleted outside Boris Editor' })).toBeVisible();
        },
        prime: async page => {
          await expect(page.getByRole('dialog', { name: 'File deleted outside Boris Editor' }).getByRole('button', { name: /Re-create file/ })).toBeFocused();
        },
        pointerClose: async page => { await page.getByRole('dialog', { name: 'File deleted outside Boris Editor' }).getByRole('button', { name: /Keep editing/ }).click(); },
        reopen: async page => { await page.getByRole('button', { name: 'Save file', exact: true }).click(); },
        assertAfterClose: async page => {
          await expect(page.getByRole('dialog', { name: 'File deleted outside Boris Editor' })).toBeHidden();
          await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# Mine\n');
          await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();
          await expect(page.getByRole('button', { name: 'Save file', exact: true })).toBeFocused();
        },
        assertReset: async page => {
          const dialog = page.getByRole('dialog', { name: 'File deleted outside Boris Editor' });
          await expect(dialog).toBeVisible();
          await expect(dialog.getByRole('button', { name: /Re-create file/ })).toBeFocused();
          await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# Mine\n');
        }
      }
    ];

    const variants: Array<{ name: string; close: (surface: ReopenCase, page: Page) => Promise<void> }> = [
      { name: 'Esc', close: async (_surface, page) => { await page.keyboard.press('Escape'); } },
      { name: 'pointer close', close: async (surface, page) => { await surface.pointerClose!(page); } }
    ];

    // Surface-major so the clean-state dialogs (create/rename/delete/palette) always run
    // before the rows that leave the buffer dirty (resolution, conflict, deleted conflict).
    for (const surface of surfaces) {
      for (const variant of variants) {
        if (!surface.pointerClose && variant.name === 'pointer close') continue;
        await test.step(`${surface.name} — ${variant.name}`, async () => {
          await page.unrouteAll({ behavior: 'ignoreErrors' });
          await installApi(page, surface.mock);
          await surface.open(page);
          await surface.prime?.(page);

          let requests = 0;
          const onRequest = (request: Request) => {
            if (surface.staleRequest.test(request.url())) requests += 1;
          };
          page.on('request', onRequest);

          await variant.close(surface, page);
          await surface.assertAfterClose(page);
          await surface.reopen(page);
          await surface.assertReset(page);
          expect(requests).toBe(surface.expectedRequests);

          page.off('request', onRequest);
          await page.keyboard.press('Escape');
        });
      }
    }
  });

  test('conflict dialog: Esc keeps editing and Enter replaces the disk version', async ({ page }) => {
    await installApi(page, { saveConflict: true });
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
    await editor.fill('# Mine\n');
    await page.getByRole('button', { name: 'Save file', exact: true }).click();
    const dialog = page.getByRole('dialog', { name: 'External changes detected' });
    await expect(dialog).toBeVisible();
    const primary = dialog.getByRole('button', { name: /Replace disk version/ });
    await expect(dialog.getByRole('button', { name: /Keep editing/ })).toContainText('Esc');
    await expect(primary).toContainText('Enter');
    await expect(primary).toBeFocused();

    // Esc keeps editing: dialog closes, the unsaved buffer survives.
    await page.keyboard.press('Escape');
    await expect(dialog).toBeHidden();
    await expect(editor).toHaveValue('# Mine\n');
    await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();

    // Enter replaces: a save request carrying the conflict fingerprint fires (mock keeps 409ing).
    await page.getByRole('button', { name: 'Save file', exact: true }).click();
    await expect(dialog).toBeVisible();
    const saveRequest = page.waitForRequest('**/api/files/save');
    await page.keyboard.press('Enter');
    expect((await saveRequest).postDataJSON()).toMatchObject({
      path: 'content/index.md', content: '# Mine\n', fingerprint: 'b'.repeat(64)
    });
    await expect(dialog).toBeVisible();
    await dialog.getByRole('button', { name: /Keep editing/ }).click();
    await expect(dialog).toBeHidden();
  });

  test('deleted-file conflict: Esc keeps editing, Discard changes discards, and Enter re-creates', async ({ page }) => {
    await installApi(page, { saveDeleted: true });
    let saveRequests = 0;
    page.on('request', request => {
      if (request.url().includes('/api/files/save')) saveRequests += 1;
    });
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
    await editor.fill('# Mine\n');
    await page.getByRole('button', { name: 'Save file', exact: true }).click();
    const dialog = page.getByRole('dialog', { name: 'File deleted outside Boris Editor' });
    await expect(dialog).toBeVisible();
    await expect(dialog.getByRole('textbox', { name: 'Your unsaved version' })).toHaveValue('# Mine\n');
    await expect(dialog.getByRole('button', { name: /Keep editing/ })).toContainText('Esc');
    await expect(dialog.getByRole('button', { name: /Discard changes/ })).toBeVisible();
    const recreate = dialog.getByRole('button', { name: /Re-create file/ });
    await expect(recreate).toContainText('Enter');
    await expect(recreate).toBeFocused();

    // Esc keeps editing: dialog closes, the dirty buffer survives.
    await page.keyboard.press('Escape');
    await expect(dialog).toBeHidden();
    await expect(editor).toHaveValue('# Mine\n');
    await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();

    // Discard changes: Shift+Tab from the focused primary lands on it, Enter discards.
    await page.getByRole('button', { name: 'Save file', exact: true }).click();
    await expect(dialog).toBeVisible();
    await page.keyboard.press('Shift+Tab');
    await expect(dialog.getByRole('button', { name: /Discard changes/ })).toBeFocused();
    const clearRequest = page.waitForRequest('**/api/recovery/clear');
    await page.keyboard.press('Enter');
    expect((await clearRequest).postDataJSON()).toMatchObject({ path: 'content/index.md' });
    await expect(dialog).toBeHidden();
    await expect(page.getByText('No file selected', { exact: true })).toBeVisible();
    await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Discarded unsaved changes for deleted file content/index.md.');
    expect(saveRequests).toBe(2);

    // Enter re-creates: reopen, dirty the buffer, save, and confirm via Enter.
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    await expect(editor).toHaveValue('# Home\n');
    await editor.fill('# Mine\n');
    await page.getByRole('button', { name: 'Save file', exact: true }).click();
    await expect(dialog).toBeVisible();
    const recreateRequest = page.waitForRequest('**/api/files/save');
    await page.keyboard.press('Enter');
    expect((await recreateRequest).postDataJSON()).toMatchObject({
      path: 'content/index.md', content: '# Mine\n', recreate: true
    });
    // The mock keeps 409ing with deleted, so the dialog stays and the buffer survives.
    await expect(dialog).toBeVisible();
    await expect(editor).toHaveValue('# Mine\n');
    await dialog.getByRole('button', { name: /Keep editing/ }).click();
    await expect(dialog).toBeHidden();
    expect(saveRequests).toBe(4);
  });

  test('command palette: Ctrl+K opens, arrows select, Enter runs, Esc closes', async ({ page }) => {
    await installApi(page);
    await expect(page.locator('footer .key-hint')).toContainText('Ctrl');
    await expect(page.locator('footer .key-hint')).toContainText('K');
    await page.keyboard.press('Control+K');
    const palette = page.getByRole('dialog', { name: 'Commands' });
    await expect(palette).toBeVisible();
    const input = palette.getByRole('combobox', { name: 'Filter commands' });
    await expect(input).toBeFocused();

    await input.fill('open');
    const listbox = palette.getByRole('listbox', { name: 'Boris commands' });
    const openOptions = listbox.getByRole('option', { name: /Open file/ });
    await expect(openOptions).toHaveCount(2);
    await expect(openOptions.first()).toHaveAttribute('aria-selected', 'true');
    await input.press('ArrowDown');
    await expect(openOptions.nth(1)).toHaveAttribute('aria-selected', 'true');
    await input.press('Enter');
    await expect(palette).toBeHidden();
    await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();

    await page.keyboard.press('Control+K');
    await expect(palette).toBeVisible();
    await page.keyboard.press('Escape');
    await expect(palette).toBeHidden();
  });

  test('completion combobox: arrows navigate, Enter inserts, Esc closes', async ({ page }) => {
    await installApi(page, {
      disk: '',
      authoring: [authoringPayload(true, [
        { id: 'guides/intro', title: 'Introduction', parent: null, role: 'trunk', status: 'published', tags: ['guide'], relations: [] },
        { id: 'guides/advanced', title: 'Advanced guides', parent: null, role: 'trunk', status: 'published', tags: ['guide'], relations: [] }
      ])]
    });
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    await page.getByRole('combobox', { name: 'Completion category', exact: true }).selectOption('wiki_link');
    const filter = page.getByRole('combobox', { name: 'Filter wiki link', exact: true });
    const hint = page.locator('.combobox-wrap .key-hint');
    await expect(hint).toContainText('navigate');
    await expect(hint).toContainText('insert');
    await expect(hint).toContainText('close');
    const listbox = page.getByRole('listbox', { name: 'Boris completion suggestions' });
    await filter.fill('guides');
    await expect(listbox).toBeVisible();
    const first = listbox.getByRole('option', { name: /guides\/intro/ });
    await expect(first).toHaveAttribute('aria-selected', 'true');
    await filter.press('ArrowDown');
    await expect(listbox.getByRole('option', { name: /guides\/advanced/ })).toHaveAttribute('aria-selected', 'true');
    await expect(first).not.toHaveAttribute('aria-selected', 'true');
    await filter.press('ArrowUp');
    await expect(first).toHaveAttribute('aria-selected', 'true');
    await filter.press('Enter');
    await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('[[guides/intro]]');

    await filter.fill('guides');
    await expect(listbox).toBeVisible();
    await filter.press('Escape');
    await expect(listbox).toBeHidden();
    await expect(filter).toHaveValue('guides');
  });

  test('recovery banner: Tab + Enter runs Restore and Discard', async ({ page }) => {
    await installApi(page, {
      recovery: [
        { path: 'content/index.md', content: '# Recovered draft\n', fingerprint: 'a'.repeat(64) },
        { path: 'content/guides/getting-started.md', content: '# Recovered guide\n', fingerprint: 'a'.repeat(64) }
      ]
    });
    const recovery = page.getByRole('complementary', { name: 'Recovered unsaved work' });
    await expect(recovery).toBeVisible();
    const hint = recovery.locator('.key-hint');
    await expect(hint).toBeVisible();
    await expect(hint).toContainText('Tab');
    await expect(hint).toContainText('Enter');

    // Enter runs Discard: the snapshot's clear request fires and its row leaves the banner.
    const discard = recovery.getByRole('button', { name: 'Discard recovery for content/guides/getting-started.md', exact: true });
    const clearRequest = page.waitForRequest('**/api/recovery/clear');
    await discard.focus();
    await page.keyboard.press('Enter');
    expect((await clearRequest).postDataJSON()).toMatchObject({ path: 'content/guides/getting-started.md' });
    await expect(recovery.getByRole('button', { name: /getting-started/ })).toHaveCount(0);

    // Enter runs Restore: the recovered content lands in the editor.
    const restore = recovery.getByRole('button', { name: 'Restore content/index.md', exact: true });
    await restore.focus();
    await page.keyboard.press('Enter');
    await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# Recovered draft\n');
    await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Recovered unsaved work for content/index.md.');
  });

  test('recovery banner: Enter on Restore while dirty routes through the resolution dialog', async ({ page }) => {
    await installApi(page, {
      recovery: [{ path: 'content/guides/getting-started.md', content: '# Recovered guide\n', fingerprint: 'a'.repeat(64) }]
    });
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
    await editor.fill('# Draft\n');
    await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();

    const recovery = page.getByRole('complementary', { name: 'Recovered unsaved work' });
    const restore = recovery.getByRole('button', { name: 'Restore content/guides/getting-started.md', exact: true });
    await restore.focus();
    await page.keyboard.press('Enter');
    const dialog = page.getByRole('dialog', { name: 'Unsaved changes' });
    await expect(dialog).toBeVisible();
    await expect(dialog.getByRole('button', { name: /Save & restore/ })).toContainText('Alt+S');
    await expect(dialog.getByRole('button', { name: /Discard & restore/ })).toContainText('Alt+D');

    // Alt+D discards the buffer without saving, then the recovered content is restored.
    let saveRequests = 0;
    page.on('request', request => {
      if (request.url().includes('/api/files/save')) saveRequests += 1;
    });
    const openRequest = page.waitForRequest('**/api/files/open');
    await page.keyboard.press('Alt+D');
    expect((await openRequest).postDataJSON()).toMatchObject({ path: 'content/guides/getting-started.md' });
    expect(saveRequests).toBe(0);
    await expect(page.getByRole('textbox', { name: 'Source for content/guides/getting-started.md' })).toHaveValue('# Recovered guide\n');
  });

  test('secondary dialog actions carry visible key hints (#526)', async ({ page }) => {
    await installApi(page);
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Draft\n');
    await page.getByRole('button', { name: 'boris.json', exact: true }).click();
    const resolution = page.getByRole('dialog', { name: 'Unsaved changes' });
    await expect(resolution.getByRole('button', { name: /Cancel/ })).toContainText('Esc');
    await resolution.getByRole('button', { name: /Cancel/ }).click();

    await installApi(page, { saveConflict: true });
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Mine\n');
    await page.getByRole('button', { name: 'Save file', exact: true }).click();
    const conflict = page.getByRole('dialog', { name: 'External changes detected' });
    await expect(conflict.getByRole('button', { name: /Load disk version/ })).toContainText('Alt+L');
    await conflict.getByRole('button', { name: /Keep editing/ }).click();

    await installApi(page, { saveDeleted: true });
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Mine\n');
    await page.getByRole('button', { name: 'Save file', exact: true }).click();
    const deleted = page.getByRole('dialog', { name: 'File deleted outside Boris Editor' });
    await expect(deleted.getByRole('button', { name: /Discard changes/ })).toContainText('Alt+D');
  });

  test('Alt+L loads the disk version in the conflict dialog (#526)', async ({ page }) => {
    await installApi(page, { saveConflict: true });
    await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
    await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Mine\n');
    await page.getByRole('button', { name: 'Save file', exact: true }).click();
    const dialog = page.getByRole('dialog', { name: 'External changes detected' });
    await expect(dialog).toBeVisible();
    await page.keyboard.press('Alt+L');
    await expect(dialog).toBeHidden();
    await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# Changed elsewhere\n');
  });

  test('closed dialogs do not expose duplicate action names to the accessibility tree (#464)', async ({ page }) => {
    await installApi(page);
    await expect(page.getByRole('button', { name: 'Create file', exact: true })).toHaveCount(1);
    await expect(page.getByRole('button', { name: 'Rename file', exact: true })).toHaveCount(1);
    await expect(page.getByRole('button', { name: 'Delete file', exact: true })).toHaveCount(1);
    await expect(page.getByRole('button', { name: /Cancel/ })).toHaveCount(0);

    await page.getByRole('button', { name: 'Create file', exact: true }).click();
    const create = page.getByRole('dialog', { name: 'Create file' });
    await expect(create).toBeVisible();
    // Closed dialogs stay out of the tree: only the open dialog exposes Cancel.
    // Both the toolbar trigger and the dialog submit are named "Create file"
    // (#969); Playwright still lists the inert toolbar, so scope the in-modal
    // action to the dialog. Shortcut chips must not glue into the name.
    await expect(page.getByRole('button', { name: 'Cancel', exact: true })).toHaveCount(1);
    await expect(create.getByRole('button', { name: 'Cancel', exact: true })).toBeVisible();
    await expect(create.getByRole('button', { name: 'Create file', exact: true })).toHaveCount(1);
    await expect(page.getByRole('button', { name: 'Create fileEnter' })).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'CancelEsc' })).toHaveCount(0);
    await page.keyboard.press('Escape');
    await expect(create).toBeHidden();
    await expect(page.getByRole('button', { name: 'Create file', exact: true })).toHaveCount(1);
    await expect(page.getByRole('button', { name: /Cancel/ })).toHaveCount(0);
  });

  test.describe('pointer conformance', () => {
    test('resolution dialog: clicking Save & switch matches Alt+S and Cancel matches Esc', async ({ page }) => {
      await installApi(page);
      await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
      const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
      await editor.fill('# Draft\n');
      await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();

      const dialog = page.getByRole('dialog', { name: 'Unsaved changes' });
      await page.getByRole('button', { name: 'boris.json', exact: true }).click();
      await expect(dialog).toBeVisible();
      // Cancel click matches Esc: dialog closes, buffer and file stay put.
      await dialog.getByRole('button', { name: /Cancel/ }).click();
      await expect(dialog).toBeHidden();
      await expect(editor).toHaveValue('# Draft\n');
      await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();

      // Save & switch click matches Alt+S: the buffer is saved, then the target opens.
      const saveRequest = page.waitForRequest('**/api/files/save');
      const openRequest = page.waitForRequest('**/api/files/open');
      await page.getByRole('button', { name: 'boris.json', exact: true }).click();
      await dialog.getByRole('button', { name: /Save & switch/ }).click();
      expect((await saveRequest).postDataJSON()).toMatchObject({ path: 'content/index.md', content: '# Draft\n' });
      expect((await openRequest).postDataJSON()).toMatchObject({ path: 'boris.json' });
      await expect(page.getByRole('textbox', { name: 'Source for boris.json' })).toBeVisible();
    });

    test('create and rename dialogs: clicking the primary matches Enter and Cancel matches Esc', async ({ page }) => {
      await installApi(page);
      let createRequests = 0;
      let renameRequests = 0;
      page.on('request', request => {
        if (request.url().includes('/api/files/create')) createRequests += 1;
        if (request.url().includes('/api/files/rename')) renameRequests += 1;
      });

      const create = page.getByRole('dialog', { name: 'Create file' });
      await page.getByRole('button', { name: 'Create file', exact: true }).click();
      await expect(create).toBeVisible();
      await create.getByRole('button', { name: /Cancel/ }).click();
      await expect(create).toBeHidden();
      expect(createRequests).toBe(0);
      await page.getByRole('button', { name: 'Create file', exact: true }).click();
      await create.getByRole('textbox', { name: 'New file path' }).fill('content/posts/pointer.md');
      await create.getByRole('button', { name: /Create file/ }).click();
      await expect(create).toBeHidden();
      expect(createRequests).toBe(1);

      await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
      const rename = page.getByRole('dialog', { name: 'Rename file' });
      await page.getByRole('button', { name: 'Rename file', exact: true }).click();
      await expect(rename).toBeVisible();
      await rename.getByRole('button', { name: /Cancel/ }).click();
      await expect(rename).toBeHidden();
      expect(renameRequests).toBe(0);
      await page.getByRole('button', { name: 'Rename file', exact: true }).click();
      await rename.getByRole('textbox', { name: 'New file path' }).fill('content/posts/pointer-renamed.md');
      await rename.getByRole('button', { name: /Rename file/ }).click();
      await expect(rename).toBeHidden();
      expect(renameRequests).toBe(1);
    });

    test('delete dialog: clicking the danger button matches Enter and Cancel matches Esc', async ({ page }) => {
      await installApi(page);
      let deleteRequests = 0;
      page.on('request', request => {
        if (request.url().includes('/api/files/delete')) deleteRequests += 1;
      });
      await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
      const dialog = page.getByRole('dialog', { name: 'Delete file' });
      await page.getByRole('button', { name: 'Delete file', exact: true }).click();
      await expect(dialog).toBeVisible();
      await dialog.getByRole('button', { name: /Cancel/ }).click();
      await expect(dialog).toBeHidden();
      expect(deleteRequests).toBe(0);
      await page.getByRole('button', { name: 'Delete file', exact: true }).click();
      const deleteRequest = page.waitForRequest('**/api/files/delete');
      await dialog.getByRole('button', { name: /Delete content\/index\.md/ }).click();
      expect((await deleteRequest).postDataJSON()).toMatchObject({ path: 'content/index.md', confirmed: true });
      await expect(dialog).toBeHidden();
      expect(deleteRequests).toBe(1);
    });

    test('conflict dialog: clicking Replace disk version matches Enter and Keep editing matches Esc', async ({ page }) => {
      await installApi(page, { saveConflict: true });
      await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
      const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
      await editor.fill('# Mine\n');
      await page.getByRole('button', { name: 'Save file', exact: true }).click();
      const dialog = page.getByRole('dialog', { name: 'External changes detected' });
      await expect(dialog).toBeVisible();

      // Keep editing click matches Esc: dialog closes, the unsaved buffer survives.
      await dialog.getByRole('button', { name: /Keep editing/ }).click();
      await expect(dialog).toBeHidden();
      await expect(editor).toHaveValue('# Mine\n');
      await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();

      // Replace disk version click matches Enter: a retry save with the conflict fingerprint fires.
      await page.getByRole('button', { name: 'Save file', exact: true }).click();
      await expect(dialog).toBeVisible();
      const saveRequest = page.waitForRequest('**/api/files/save');
      await dialog.getByRole('button', { name: /Replace disk version/ }).click();
      expect((await saveRequest).postDataJSON()).toMatchObject({
        path: 'content/index.md', content: '# Mine\n', fingerprint: 'b'.repeat(64)
      });
      await expect(dialog).toBeVisible();
      await dialog.getByRole('button', { name: /Keep editing/ }).click();
      await expect(dialog).toBeHidden();
    });

    test('deleted-file conflict: clicking Re-create file matches Enter', async ({ page }) => {
      await installApi(page, { saveDeletedOnce: true });
      await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
      const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
      await editor.fill('# Mine\n');
      await page.getByRole('button', { name: 'Save file', exact: true }).click();
      const dialog = page.getByRole('dialog', { name: 'File deleted outside Boris Editor' });
      await expect(dialog).toBeVisible();
      await expect(dialog.getByRole('textbox', { name: 'Your unsaved version' })).toHaveValue('# Mine\n');
      const recreateRequest = page.waitForRequest('**/api/files/save');
      await dialog.getByRole('button', { name: /Re-create file/ }).click();
      expect((await recreateRequest).postDataJSON()).toMatchObject({
        path: 'content/index.md', content: '# Mine\n', recreate: true
      });
      await expect(dialog).toBeHidden();
      await expect(editor).toHaveValue('# Mine\n');
      await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Saved content/index.md.');
      await expect(page.getByText('Saved on disk', { exact: true })).toBeVisible();
    });

    test('deleted-file conflict: clicking Discard changes discards the buffer', async ({ page }) => {
      await installApi(page, { saveDeleted: true });
      let saveRequests = 0;
      page.on('request', request => {
        if (request.url().includes('/api/files/save')) saveRequests += 1;
      });
      await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
      const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
      await editor.fill('# Mine\n');
      await page.getByRole('button', { name: 'Save file', exact: true }).click();
      const dialog = page.getByRole('dialog', { name: 'File deleted outside Boris Editor' });
      await expect(dialog).toBeVisible();
      const clearRequest = page.waitForRequest('**/api/recovery/clear');
      await dialog.getByRole('button', { name: /Discard changes/ }).click();
      expect((await clearRequest).postDataJSON()).toMatchObject({ path: 'content/index.md' });
      await expect(dialog).toBeHidden();
      await expect(page.getByText('No file selected', { exact: true })).toBeVisible();
      await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Discarded unsaved changes for deleted file content/index.md.');
      expect(saveRequests).toBe(1);
    });

    test('command palette: Cancel and backdrop click dismiss without running an action (#527)', async ({ page }) => {
      await installApi(page);
      let createRequests = 0;
      page.on('request', request => {
        if (request.url().includes('/api/files/create')) createRequests += 1;
      });
      await page.getByRole('button', { name: 'Create file', exact: true }).focus();
      await page.keyboard.press('Control+K');
      const palette = page.getByRole('dialog', { name: 'Commands' });
      await expect(palette).toBeVisible();
      await expect(palette.getByRole('button', { name: /Cancel/ })).toContainText('Esc');
      await palette.getByRole('button', { name: /Cancel/ }).click();
      await expect(palette).toBeHidden();
      await expect(page.getByRole('button', { name: 'Create file', exact: true })).toBeFocused();
      expect(createRequests).toBe(0);

      await page.keyboard.press('Control+K');
      await expect(palette).toBeVisible();
      const box = await palette.boundingBox();
      expect(box).not.toBeNull();
      await page.mouse.click(Math.max(8, box!.x - 16), Math.max(8, box!.y - 16));
      await expect(palette).toBeHidden();
      expect(createRequests).toBe(0);
    });

    test('command palette: clicking an option matches Enter', async ({ page }) => {
      await installApi(page);
      await page.keyboard.press('Control+K');
      const palette = page.getByRole('dialog', { name: 'Commands' });
      await expect(palette).toBeVisible();
      const input = palette.getByRole('combobox', { name: 'Filter commands' });
      await input.fill('open');
      const listbox = palette.getByRole('listbox', { name: 'Boris commands' });
      await listbox.getByRole('option', { name: /content\/index\.md/ }).click();
      await expect(palette).toBeHidden();
      await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();
    });

    test('recovery banner: clicking Restore and Discard matches Enter', async ({ page }) => {
      await installApi(page, {
        recovery: [
          { path: 'content/index.md', content: '# Recovered draft\n', fingerprint: 'a'.repeat(64) },
          { path: 'content/guides/getting-started.md', content: '# Recovered guide\n', fingerprint: 'a'.repeat(64) }
        ]
      });
      const recovery = page.getByRole('complementary', { name: 'Recovered unsaved work' });
      await expect(recovery).toBeVisible();
      const clearRequest = page.waitForRequest('**/api/recovery/clear');
      await recovery.getByRole('button', { name: 'Discard recovery for content/guides/getting-started.md', exact: true }).click();
      expect((await clearRequest).postDataJSON()).toMatchObject({ path: 'content/guides/getting-started.md' });
      await expect(recovery.getByRole('button', { name: /getting-started/ })).toHaveCount(0);
      await recovery.getByRole('button', { name: 'Restore content/index.md', exact: true }).click();
      await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# Recovered draft\n');
    });
  });
});

const graphFiles = [
  { path: 'boris.json' },
  { path: 'content/index.md' },
  { path: 'content/guides/intro.md' },
  { path: 'content/guides/intro-tips.md' }
];

test('graph inspector is a read-only view of Boris graph.json (#418 M6)', async ({ page }) => {
  await installApi(page, { files: graphFiles });
  await expect(page.getByRole('status', { name: 'Graph status' })).toContainText('Boris graph ready (3 pages).');
  await page.getByRole('button', { name: 'content/guides/intro-tips.md', exact: true }).click();
  const graph = page.locator('#graph');
  await expect(graph).toContainText('guides/intro-tips · Intro Tips · satellite');
  await expect(graph.getByRole('button', { name: 'Go to parent guides/intro', exact: true })).toBeVisible();
  await expect(graph.getByRole('button', { name: 'Run impact on guides/intro-tips', exact: true })).toBeVisible();
  await expect(graph.getByRole('button', { name: /Go to backlink parent ← guides\/intro-tips/ })).toHaveCount(0);

  const openRequest = page.waitForRequest('**/api/files/open');
  await graph.getByRole('button', { name: 'Go to parent guides/intro', exact: true }).focus();
  await page.keyboard.press('Enter');
  expect((await openRequest).postDataJSON()).toMatchObject({ path: 'content/guides/intro.md' });
  await expect(page.getByRole('textbox', { name: 'Source for content/guides/intro.md' })).toBeVisible();
  await expect(graph.getByRole('button', { name: /Go to child guides\/intro-tips/ })).toBeVisible();
  await expect(graph.getByRole('button', { name: /Go to backlink parent ← guides\/intro-tips/ })).toBeVisible();
  await expect(graph.getByRole('button', { name: /Go to backlink reference ← index/ })).toBeVisible();
});

test('wiki-link tokens in the buffer resolve through the Boris graph (#418 M6)', async ({ page }) => {
  await installApi(page, { files: graphFiles, disk: 'See [[guides/intro]] and [[missing-page]].\n' });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  const graph = page.locator('#graph');
  await expect(graph.getByRole('button', { name: 'Go to wiki link guides/intro', exact: true })).toBeVisible();
  await expect(graph.getByText('Unresolved wiki link missing-page')).toBeVisible();
  const openRequest = page.waitForRequest('**/api/files/open');
  await graph.getByRole('button', { name: 'Go to wiki link guides/intro', exact: true }).focus();
  await page.keyboard.press('Enter');
  expect((await openRequest).postDataJSON()).toMatchObject({ path: 'content/guides/intro.md' });
});

test('the command palette jumps to a graph entity by title (#418 M6)', async ({ page }) => {
  await installApi(page, { files: graphFiles });
  await page.keyboard.press('Control+K');
  const palette = page.getByRole('dialog', { name: 'Commands' });
  const input = palette.getByRole('combobox', { name: 'Filter commands' });
  await input.fill('Introduction');
  const option = palette.getByRole('listbox', { name: 'Boris commands' }).getByRole('option', { name: /Go to guides\/intro/ });
  await expect(option).toContainText('Introduction');
  const openRequest = page.waitForRequest('**/api/files/open');
  await input.press('Enter');
  expect((await openRequest).postDataJSON()).toMatchObject({ path: 'content/guides/intro.md' });
  await expect(page.getByRole('textbox', { name: 'Source for content/guides/intro.md' })).toBeVisible();
});

test('Run impact on this page uses the current graph entity (#418 M6)', async ({ page }) => {
  await installApi(page, {
    files: graphFiles,
    commands: { impact: commandResult('impact', { impact: [{ endpoint_type: 'page', value: 'guides/intro' }] }) }
  });
  await page.getByRole('button', { name: 'content/guides/intro.md', exact: true }).click();
  const request = page.waitForRequest('**/api/commands/run');
  await page.getByRole('button', { name: 'Run impact on guides/intro', exact: true }).focus();
  await page.keyboard.press('Enter');
  expect((await request).postDataJSON()).toMatchObject({ mode: 'impact', impact_id: 'guides/intro' });
  await expect(page.getByRole('heading', { name: 'Impact results' })).toBeVisible();
  await expect(page.getByText('page: guides/intro')).toBeVisible();
});

test('Cooklang trees expose a read-only recipe facet and recipeRef navigation (#418 M7)', async ({ page }) => {
  const cookGraph = graphPayload();
  const graph = cookGraph.graph as {
    nodes: Array<Record<string, unknown>>;
  };
  graph.nodes[0] = {
    ...graph.nodes[0],
    id: 'carbonara',
    sourcePath: 'carbonara.cook',
    title: 'Spaghetti Carbonara',
    recipe: cookRecipe()
  };
  graph.nodes.push({
    index: 3, id: 'sauces/pepper-oil', sourcePath: 'sauces/pepper-oil.cook', role: 'satellite',
    parent: 'index', parentIndex: 2, title: 'Pepper oil', status: 'published', tags: [], bodyOffset: 20,
    recipe: { ingredients: [], cookware: [], timers: [] }
  });
  await installApi(page, {
    inputMode: 'cooklang',
    files: [
      { path: 'boris.json' },
      { path: 'content/carbonara.cook' },
      { path: 'content/sauces/pepper-oil.cook' }
    ],
    graph: [cookGraph],
    commands: {
      recipe_scale: commandResult('recipe_scale', { recipe_scale_view: cookScaleView() })
    }
  });
  await expect(page.getByText(/Cooklang tree/)).toBeVisible();
  await page.getByRole('button', { name: 'Create file', exact: true }).click();
  await expect(page.getByRole('dialog', { name: 'Create file' }).getByRole('textbox', { name: 'New file path' })).toHaveValue('content/new-recipe.cook');
  await page.keyboard.press('Escape');

  await page.getByRole('button', { name: 'content/carbonara.cook', exact: true }).click();
  const recipe = page.locator('.recipe-pane');
  await expect(recipe.getByRole('heading', { name: 'Recipe' })).toBeVisible();
  await expect(recipe).toContainText('spaghetti');
  await expect(recipe).toContainText('400 g');
  await expect(recipe.getByRole('button', { name: 'Print this recipe', exact: true })).toBeVisible();
  await expect(recipe.getByRole('textbox', { name: 'Scale factor', exact: true })).toBeVisible();
  await expect(recipe.getByRole('button', { name: 'Scale recipe', exact: true })).toBeVisible();
  await expect(recipe.getByRole('button', { name: 'Reset scale', exact: true })).toBeVisible();
  await recipe.getByRole('textbox', { name: 'Scale factor', exact: true }).fill('2');
  const scaleRequest = page.waitForRequest('**/api/commands/run');
  await recipe.getByRole('button', { name: 'Scale recipe', exact: true }).click();
  expect((await scaleRequest).postDataJSON()).toMatchObject({
    mode: 'recipe_scale', recipe_scale_id: 'carbonara', recipe_scale_factor: '2'
  });
  await expect(recipe).toContainText('400 g → 800 g');
  await expect(recipe).toContainText('some');
  await expect(recipe).not.toContainText('some →');
  await expect(recipe).toContainText('9 minutes');
  await expect(recipe).not.toContainText('9 minutes →');
  await recipe.getByRole('button', { name: 'Reset scale', exact: true }).click();
  await expect(recipe).toContainText('400 g');
  await expect(recipe).not.toContainText('400 g → 800 g');
  const openRequest = page.waitForRequest('**/api/files/open');
  await recipe.getByRole('button', { name: 'Go to recipe sauces/pepper-oil', exact: true }).focus();
  await page.keyboard.press('Enter');
  expect((await openRequest).postDataJSON()).toMatchObject({ path: 'content/sauces/pepper-oil.cook' });
});

test('.cook graph diagnostics are labeled position-approximate (#418 M7)', async ({ page }) => {
  await installApi(page, {
    inputMode: 'cooklang',
    files: [{ path: 'content/carbonara.cook' }],
    commands: {
      ir_build: commandResult('ir_build', {
        exit_code: 1, failure_class: 'content',
        problems: [{
          severity: 'error', code: 'EREFERENCEMISSING', message: 'Missing recipe.', remediation: '',
          source_path: 'carbonara.cook', line: 4, column: 1, id: null, origin: 'build_report',
          position_confidence: 'best_effort', packet: 'code: EREFERENCEMISSING'
        }]
      })
    }
  });
  await page.getByRole('button', { name: 'Build diagnostics', exact: true }).click();
  await expect(page.getByText('Position approximate: graph diagnostic on adapted Markdown, not the .cook line')).toBeVisible();
});

test('theme layouts list closed slots and preview widths are named (#418 M8)', async ({ page }) => {
  await installApi(page, {
    files: [
      { path: 'boris.json' },
      { path: 'content/index.md' },
      { path: 'themes/boris/layouts/main.html' },
      { path: 'themes/boris/assets/css/site.css' }
    ],
    disk: '<html><body>{{title}}{{content}}{{nav}}</body></html>\n',
    commands: {
      html_build: commandResult('html_build', {
        report_version: 'html-build-report-0.2.0',
        problems: [{
          severity: 'info', code: 'ILAYOUTSELECTED', message: 'layout rule id:index selected themes/boris/layouts/main.html',
          remediation: '', source_path: 'index.md', line: 1, column: 1, id: 'index',
          origin: 'build_report', position_confidence: 'exact', packet: 'code: ILAYOUTSELECTED'
        }, {
          severity: 'info', code: 'ILAYOUTSELECTED', message: 'layout fallback selected themes/boris/layouts/main.html',
          remediation: '', source_path: 'about.md', line: 1, column: 1, id: 'about',
          origin: 'build_report', position_confidence: 'exact', packet: 'code: ILAYOUTSELECTED'
        }]
      })
    }
  });
  await page.getByRole('button', { name: 'themes/boris/layouts/main.html', exact: true }).click();
  const theme = page.locator('.theme-pane');
  await expect(theme.getByRole('heading', { name: 'Theme layout' })).toBeVisible();
  await expect(theme).toContainText('Present:');
  await expect(theme).toContainText('{{title}}');
  await expect(theme).toContainText('{{content}}');
  await expect(theme.getByRole('button', { name: 'Open themes/boris/assets/css/site.css', exact: true })).toBeVisible();
  await expect(theme).toContainText('when the target has layout rules');

  await page.getByRole('button', { name: 'Build HTML', exact: true }).click();
  await expect(theme.getByRole('button', { name: /layout rule id:index selected/ })).toBeVisible();
  await expect(theme.getByRole('button', { name: /layout fallback selected/ })).toBeVisible();

  await expect(page.getByRole('group', { name: 'Preview width' })).toBeVisible();
  await page.getByRole('button', { name: 'Rebuild preview', exact: true }).click();
  await page.getByRole('radio', { name: '375px', exact: true }).check();
  await expect(page.getByRole('radio', { name: '375px', exact: true })).toBeChecked();
  const frame = await (await page.locator('#preview iframe').elementHandle())!.contentFrame();
  await expect.poll(() => frame!.evaluate(() => innerWidth)).toBe(375);
  await expect(page.getByText('Accessibility review aid')).toBeVisible();
  await page.getByText('Accessibility review aid').click();
  await expect(page.getByText(/does not replace a screen reader/)).toBeVisible();
});

for (const theme of ['light', 'dark']) {
  for (const reducedMotion of ['reduce', 'no-preference'] as const) {
    test(`preview CSS viewports stay truthful in Review (${theme}, ${reducedMotion})`, async ({ page }) => {
      await page.emulateMedia({ reducedMotion });
      await page.addInitScript(theme => localStorage.setItem('boris-editor-theme', theme), theme);
      await installApi(page, {
        previewState: {
          phase: 'success', generation: 7, exit_code: 0, used_stderr_fallback: false,
          message: 'Current output.', preview_url: 'https://preview.invalid/?token=test'
        }
      });
      const iframe = page.locator('#preview iframe');
      const frame = await (await iframe.elementHandle())!.contentFrame();
      await expect(iframe).toHaveAttribute('sandbox', 'allow-same-origin');
      for (const width of [1440, 768, 375]) {
        await page.setViewportSize({ width, height: 900 });
        for (const target of [375, 768, 1440, 375]) {
          await page.getByRole('radio', { name: `${target}px`, exact: true }).check();
          await expect.poll(() => frame!.evaluate(() => innerWidth)).toBe(target);
          await expect.poll(() => page.evaluate(() => document.documentElement.scrollWidth)).toBe(width);
          await expect(page.getByText(`${target}px CSS viewport, at actual size. Scroll horizontally to inspect the rest.`, { exact: true })).toBeVisible();
        }
        await page.getByRole('radio', { name: '1440px', exact: true }).focus();
        await page.keyboard.press('Space');
        await page.keyboard.press('Tab');
        const viewport = page.getByRole('region', { name: 'Scrollable site preview', exact: true });
        await expect(page.getByRole('button', { name: 'Focus preview' })).toBeFocused();
        await page.keyboard.press('Enter');
        await expect(viewport).toBeFocused();
        const ring = await viewport.evaluate(el => {
          const style = getComputedStyle(el);
          return { width: Number.parseFloat(style.outlineWidth), style: style.outlineStyle };
        });
        expect(ring.width).toBeGreaterThan(0);
        expect(ring.style).toBe('solid');
        await viewport.press('ArrowRight');
        await expect.poll(() => viewport.evaluate(el => el.scrollLeft)).toBeGreaterThan(0);
        await page.getByRole('radio', { name: 'Full pane', exact: true }).check();
        const available = await viewport.evaluate(el => el.clientWidth);
        await expect.poll(() => frame!.evaluate(() => innerWidth)).toBe(available);
        await expect(iframe).toHaveAttribute('src', /generation=7$/);
      }
      await page.getByRole('radio', { name: '768px', exact: true }).check();
      await page.route('**/api/preview/rebuild', route => route.fulfill({
        contentType: 'application/json',
        body: JSON.stringify({
          phase: 'stale', generation: 7, exit_code: 1, stale_reason: 'failed_rebuild',
          used_stderr_fallback: true, message: 'Last valid output is stale.',
          preview_url: 'https://preview.invalid/?token=test'
        })
      }));
      await page.getByRole('button', { name: 'Rebuild preview', exact: true }).click();
      await expect(page.locator('.preview-state')).toHaveAttribute('data-tone', 'danger');
      await expect(iframe).toHaveAttribute('src', /generation=7$/);
      const staleFrame = await (await iframe.elementHandle())!.contentFrame();
      await expect.poll(() => staleFrame!.evaluate(() => innerWidth)).toBe(768);
      await expect(staleFrame!.getByRole('heading', { name: 'Compiler output' })).toBeVisible();
    });
  }
}

test('cold Author hints offer the existing diagnostics flow and recover after failure (#1140)', async ({ page }) => {
  await installApi(page, {
    density: 'author',
    authoring: [authoringPayload(false), authoringPayload(true)],
    graph: [graphPayload(false), graphPayload(true)],
    commandByCall: [
      commandResult('ir_build', { exit_code: 1, failure_class: 'content' }),
      commandResult('ir_build')
    ]
  });
  await expect(page.getByRole('button', { name: 'Author', exact: true })).toHaveAttribute('aria-pressed', 'true');
  await page.locator('.authoring-collapse > summary').click();
  await page.getByRole('combobox', { name: 'Completion category', exact: true }).selectOption('entity');
  const build = page.getByRole('button', { name: 'Build diagnostics for hints', exact: true });
  await expect(build).toBeVisible();
  const calls: string[] = [];
  page.on('request', request => {
    if (request.url().endsWith('/api/commands/run')) calls.push(request.postDataJSON().mode);
  });
  const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
  await editor.fill('# Unsaved author work\n');
  await build.focus();
  await page.keyboard.press('Enter');
  const resolution = page.getByRole('dialog', { name: 'Unsaved changes' });
  await expect(resolution).toBeVisible();
  await resolution.getByRole('button', { name: 'Cancel', exact: true }).click();
  expect(calls).toEqual([]);
  await expect(page.locator('#problems')).toBeFocused();
  await expect(editor).toHaveValue('# Unsaved author work\n');
  await build.click();
  await resolution.getByRole('button', { name: /Discard.*run/ }).click();
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Content or graph failure (exit 1)');
  await expect(build).toBeVisible();
  await build.click();
  await expect(page.getByText('Boris completion index ready from boris/2026.12.3.')).toBeVisible();
  await expect(page.getByRole('status', { name: 'Graph status' })).toContainText('Boris graph ready');
  expect(calls).toEqual(['ir_build', 'ir_build']);
  await expect(build).toHaveCount(0);
});

for (const theme of ['light', 'dark']) {
  test(`unsupported layout hints use the existing command path without editing read-only files (${theme}, #1140)`, async ({ page }) => {
    const path = 'themes/boris/layouts/main.html';
    await page.addInitScript(theme => localStorage.setItem('boris-editor-theme', theme), theme);
    await installApi(page, {
      density: 'author', lastOpen: path,
      files: [{ path }],
      authoring: [
        { ...authoringPayload(false), completion_status: 'unsupported' },
        { ...authoringPayload(false), completion_status: 'unsupported' },
        authoringPayload(true)
      ]
    });
    await page.route('**/api/files/probe', route => route.fulfill({
      contentType: 'application/json', body: JSON.stringify({ status: 'unchanged', read_only: true })
    }));
    await page.route('**/api/files/open', route => route.fulfill({
      contentType: 'application/json',
      body: JSON.stringify({ path, content: '{{content}}', fingerprint: 'a'.repeat(64), read_only: true })
    }));
    await page.reload();
    const editor = page.getByRole('textbox', { name: `Source for ${path}` });
    await expect(editor).toHaveAttribute('readonly', '');
    const themePane = page.locator('.theme-pane');
    await expect(themePane).toContainText('stale or unsupported');
    const build = themePane.getByRole('button', { name: 'Build diagnostics for layout slots', exact: true });
    let release!: () => void;
    const pending = new Promise<void>(resolve => { release = resolve; });
    let calls = 0;
    await page.route('**/api/commands/run', async route => {
      calls += 1;
      expect(route.request().postDataJSON()).toEqual({ mode: 'ir_build' });
      if (calls === 1) {
        await pending;
        await route.fulfill({ status: 502, contentType: 'application/json', body: JSON.stringify({ error: 'unsupported_boris_artifact' }) });
      } else {
        await route.fulfill({ contentType: 'application/json', body: JSON.stringify(commandResult('ir_build')) });
      }
    });
    await build.focus();
    await page.keyboard.press('Enter');
    await expect(build).toBeDisabled();
    await expect(build).toHaveAttribute('aria-busy', 'true');
    await expect(page.getByRole('button', { name: 'Build diagnostics for hints', exact: true })).toBeDisabled();
    expect(calls).toBe(1);
    release();
    await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Could not run Build diagnostics');
    await expect(build).toBeEnabled();
    await expect(themePane).not.toContainText('Present:');
    await build.click();
    await expect(themePane).toContainText('Present:');
    await expect(editor).toHaveValue('{{content}}');
    await expect(editor).toHaveAttribute('readonly', '');
    expect(calls).toBe(2);
  });
}

test('layout-hint request failures offer refresh, not a false build-required state (#1140)', async ({ page }) => {
  const path = 'themes/boris/layouts/main.html';
  await installApi(page, { density: 'author', lastOpen: path, files: [{ path }], authoring: [authoringPayload(false)] });
  const theme = page.locator('.theme-pane');
  await expect(theme).toContainText('Layout hints have not been built yet.');
  await expect(theme.getByRole('button', { name: 'Build diagnostics for layout slots', exact: true })).toBeVisible();
  await page.route('**/api/authoring', route => route.fulfill({
    status: 503, contentType: 'application/json', body: JSON.stringify({ error: 'host_unavailable' })
  }));
  await page.reload();
  await expect(theme).toContainText('Layout hints could not be loaded or refreshed.');
  await expect(theme.getByRole('button', { name: /Build diagnostics/ })).toHaveCount(0);
  const refresh = theme.getByRole('button', { name: 'Refresh layout hints', exact: true });
  await refresh.click();
  await page.locator('.authoring-collapse > summary').click();
  await expect(page.getByText('Boris authoring hints could not be refreshed. Previous suggestions, if any, are unchanged.')).toBeVisible();
  await expect(theme).not.toContainText('have not been built');
  await page.route('**/api/authoring', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({ ...authoringPayload(), completion: { ...authoringPayload().completion, layout_slots: [] } })
  }));
  await refresh.click();
  await expect(theme).toContainText('Boris reported no layout slots in the current completion index.');
  await expect(theme.getByRole('button', { name: /Build diagnostics/ })).toHaveCount(0);
  await page.route('**/api/authoring', route => route.fulfill({
    contentType: 'application/json', body: JSON.stringify(authoringPayload())
  }));
  await page.getByRole('button', { name: 'Refresh Boris suggestions', exact: true }).click();
  await expect(theme).toContainText('Absent: {{content}}');
  await page.route('**/api/authoring', route => route.fulfill({
    status: 502, contentType: 'application/json', body: JSON.stringify({ error: 'unsupported_boris_artifact' })
  }));
  await page.getByRole('button', { name: 'Refresh Boris suggestions', exact: true }).click();
  await expect(theme).toContainText('Layout hints could not be loaded or refreshed.');
  await expect(theme).toContainText('Absent: {{content}}');
});

test('saving from the inline diagnostics action uses dirty-buffer resolution (#1140)', async ({ page }) => {
  await installApi(page, {
    density: 'author',
    authoring: [authoringPayload(false), authoringPayload(true)]
  });
  const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
  await editor.fill('# Save this author work\n');
  await page.locator('.authoring-collapse > summary').click();
  const save = page.waitForRequest('**/api/files/save');
  const command = page.waitForRequest('**/api/commands/run');
  await page.getByRole('button', { name: 'Build diagnostics for hints', exact: true }).click();
  await page.getByRole('dialog', { name: 'Unsaved changes in content/index.md' })
    .getByRole('button', { name: 'Save & run', exact: true }).click();
  expect((await save).postDataJSON().content).toBe('# Save this author work\n');
  expect((await command).postDataJSON()).toEqual({ mode: 'ir_build' });
  await expect(page.getByText('Boris completion index ready from boris/2026.12.3.')).toBeVisible();
  await expect(editor).toHaveValue('# Save this author work\n');
  await expect(page.getByRole('button', { name: 'Save file', exact: true })).toBeDisabled();
});

test('a no-match file filter can be cleared by keyboard without changing the buffer (#1140)', async ({ page }) => {
  await installApi(page, { density: 'author' });
  const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
  await editor.fill('# Keep my work\n');
  const filter = page.getByRole('textbox', { name: 'Filter project files' });
  await filter.fill('no-matching-file');
  await expect(page.getByRole('status', { name: 'Project files status' })).toContainText('No project files match');
  await filter.press('Tab');
  const clear = page.getByRole('button', { name: 'Clear file filter', exact: true });
  await expect(clear).toBeFocused();
  await page.keyboard.press('Enter');
  await expect(filter).toHaveValue('');
  await expect(filter).toBeFocused();
  await expect(page.getByRole('button', { name: 'content/index.md', exact: true })).toHaveAttribute('aria-current', 'page');
  await expect(editor).toHaveValue('# Keep my work\n');
});

test('graph inspector refreshes after a successful diagnostics build (#418 M6)', async ({ page }) => {
  await installApi(page, {
    graph: [graphPayload(false), graphPayload(true)],
    commands: { ir_build: commandResult('ir_build') }
  });
  await expect(page.getByRole('status', { name: 'Graph status' })).toContainText('Build diagnostics to create the Boris graph.');
  await page.getByRole('button', { name: 'Build diagnostics', exact: true }).click();
  await expect(page.getByRole('status', { name: 'Graph status' })).toContainText('Boris graph ready (3 pages).');
});

test('Export graph stays disabled until diagnostics exist (#985)', async ({ page }) => {
  await installApi(page, { graph: [graphPayload(false)] });
  await expect(page.getByRole('button', { name: 'Export graph', exact: true })).toBeDisabled();
  await expect(page.getByRole('status', { name: 'Graph status' })).toContainText('Build diagnostics to create the Boris graph.');
});

test('Export graph runs allowlisted boris graph and offers the document (#985)', async ({ page }) => {
  const mermaid = 'graph TD\n  p0["Home"]:::trunk\n';
  await installApi(page, {
    files: graphFiles,
    commands: { graph_export: commandResult('graph_export', { graph_document: mermaid }) }
  });
  const graph = page.locator('#graph');
  await expect(graph.getByRole('button', { name: 'Export graph', exact: true })).toBeEnabled();
  const request = page.waitForRequest('**/api/commands/run');
  await graph.getByRole('combobox', { name: 'Export format', exact: true }).selectOption('dot');
  await graph.getByRole('button', { name: 'Export graph', exact: true }).focus();
  await page.keyboard.press('Enter');
  expect((await request).postDataJSON()).toMatchObject({ mode: 'graph_export', graph_format: 'dot' });
  await expect(graph.getByRole('textbox', { name: 'Exported Graphviz DOT' })).toHaveValue(mermaid);
  await expect(graph.getByRole('button', { name: 'Copy export', exact: true })).toBeVisible();
  await expect(graph.getByRole('button', { name: 'Download export', exact: true })).toBeVisible();
});

test('publication pane plans an existing profile and does not deploy (#418 M9)', async ({ page }) => {
  const plan = {
    format: 'boris-publication-plan',
    schema_version: 1,
    input: 'content',
    input_format: 'markdown',
    site: { url: 'https://owner.github.io/boris', title: 'Boris', description: null },
    publication: {
      target: 'github-pages',
      base_url: 'https://owner.github.io/boris',
      origin: 'https://owner.github.io',
      base_path: '/boris',
      site_kind: 'project-site'
    },
    targets: [{ name: 'public', output: 'dist', public: true, theme: 'themes/boris', layout: null }],
    editions: { ir: null, rag: null, context: null }
  };
  await installApi(page, {
    publication: {
      profiles: [{ path: 'boris.json' }, { path: 'standard-site.json' }],
      proof: {
        path: 'dist/_boris/proof/proof-pack.json',
        html_path: 'dist/_boris/proof/index.html',
        target: 'public',
        schema_version: '1',
        overall_presentation_status: 'verified',
        artifacts_total: 2,
        checks_total: 3,
        findings_total: 0,
        claims_total: 3
      }
    },
    commands: { plan: commandResult('plan', { publication_plan: plan }) }
  });
  const publication = page.locator('#publication');
  await expect(publication.getByRole('heading', { name: 'Publication' })).toBeVisible();
  await expect(publication.getByRole('status', { name: 'Publication status' })).toContainText('Local Proof Pack present');
  await expect(page.getByRole('combobox', { name: 'Publication profile', exact: true })).toBeVisible();
  await page.getByRole('combobox', { name: 'Publication profile', exact: true }).selectOption('boris.json');
  const run = page.getByRole('button', { name: 'Run publication plan', exact: true });
  await expect(run).toHaveText('Run publication plan');
  const planRequest = page.waitForRequest('**/api/commands/run');
  await run.focus();
  await page.keyboard.press('Enter');
  expect((await planRequest).postDataJSON()).toMatchObject({ mode: 'plan', profile: 'boris.json' });
  await expect(publication.getByRole('heading', { name: 'Normalized plan' })).toBeVisible();
  await expect(publication).toContainText('github-pages');
  await expect(publication).toContainText('https://owner.github.io/boris');
  await expect(publication).toContainText('public → dist');
  await expect(publication).toContainText('does not run that workflow');
  await expect(publication.getByRole('heading', { name: 'Local evidence' })).toBeVisible();
  await expect(publication).toContainText('no-deployment-verification');
  await expect(page.getByRole('button', { name: 'Deploy', exact: true })).toHaveCount(0);
});

test('Verify proof runs allowlisted boris proof verify (#986)', async ({ page }) => {
  const report = 'boris proof verify: dist/_boris/proof/checks.json\n  checks: 3/3 passed\nverdict: pass\n';
  await installApi(page, {
    publication: {
      profiles: [{ path: 'boris.json' }],
      proof: {
        path: 'dist/_boris/proof/proof-pack.json',
        html_path: 'dist/_boris/proof/index.html',
        target: 'public',
        schema_version: '1',
        overall_presentation_status: 'verified',
        artifacts_total: 2,
        checks_total: 3,
        findings_total: 0,
        claims_total: 3
      }
    },
    commands: { proof_verify: commandResult('proof_verify', { proof_report: report }) }
  });
  const publication = page.locator('#publication');
  const request = page.waitForRequest('**/api/commands/run');
  await publication.getByRole('button', { name: 'Verify proof', exact: true }).focus();
  await page.keyboard.press('Enter');
  expect((await request).postDataJSON()).toMatchObject({ mode: 'proof_verify' });
  await expect(publication.getByRole('heading', { name: 'Proof verify report' })).toBeVisible();
  await expect(publication).toContainText('verdict: pass');
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Verify proof finished: Success');
  await expect(page.locator('#problems').getByRole('heading', { name: 'Proof verify report' })).toBeVisible();
});

function visibleLabel(text: string): string {
  return text
    .replace(/\s+/g, ' ')
    .replace(/\b(Enter|Esc|Alt\+[A-Za-z]|Ctrl|Cmd|Tab)\b/g, '')
    .replace(/(Enter|Esc|Alt\+[A-Za-z])$/, '')
    .replace(/\s+/g, ' ')
    .trim();
}

async function assertNamedControls(root: ReturnType<Page['locator']>) {
  const buttons = root.getByRole('button');
  const count = await buttons.count();
  expect(count).toBeGreaterThan(0);
  for (let index = 0; index < count; index += 1) {
    const button = buttons.nth(index);
    if (!(await button.isVisible())) continue;
    // Icon zoom controls keep a compact glyph plus an explicit aria-label;
    // graph-map.spec.ts pins those names.
    if (await button.evaluate((el) => el.closest('.graph-map-controls') !== null)) continue;
    const text = visibleLabel(await button.innerText());
    await expect(button).toHaveAccessibleName(/\S/);
    if (text.length > 0) await expect(button).toHaveAccessibleName(new RegExp(text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')));
  }
  const links = root.getByRole('link');
  const linkCount = await links.count();
  for (let index = 0; index < linkCount; index += 1) {
    const link = links.nth(index);
    if (!(await link.isVisible())) continue;
    const text = visibleLabel(await link.innerText());
    await expect(link).toHaveAccessibleName(/\S/);
    if (text.length > 0) await expect(link).toHaveAccessibleName(new RegExp(text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')));
  }
}

test('chrome buttons and links expose Show-names analog labels (#418 M10)', async ({ page }) => {
  await installApi(page);
  await assertNamedControls(page.locator('header, .section-nav, #project, #source, #publication, #problems, #preview, footer'));
  await page.getByRole('button', { name: 'Create file', exact: true }).focus();
  await page.keyboard.press('Enter');
  const create = page.getByRole('dialog', { name: 'Create file' });
  await expect(create.getByRole('textbox', { name: 'New file path' })).toBeFocused();
  await assertNamedControls(create);
  await page.keyboard.press('Escape');
});

test('Textile-only trees prefill a .textile create path (#418 M10)', async ({ page }) => {
  await installApi(page, { inputMode: 'textile' });
  await expect(page.getByText(/Textile tree/)).toBeVisible();
  await page.getByRole('button', { name: 'Create file', exact: true }).focus();
  await page.keyboard.press('Enter');
  await expect(page.getByRole('dialog', { name: 'Create file' }).getByRole('textbox', { name: 'New file path' })).toHaveValue('content/new-page.textile');
});

test('the 14 #418 actions are completable from the keyboard (#418 M10)', async ({ page }) => {
  const cookGraph = graphPayload();
  const graph = cookGraph.graph as { nodes: Array<Record<string, unknown>> };
  graph.nodes.push({
    index: 3, id: 'carbonara', sourcePath: 'carbonara.cook', role: 'trunk',
    parent: null, parentIndex: null, title: 'Carbonara', status: 'published', tags: [], bodyOffset: 20,
    recipe: cookRecipe()
  });
  graph.nodes.push({
    index: 4, id: 'sauces/pepper-oil', sourcePath: 'sauces/pepper-oil.cook', role: 'satellite',
    parent: 'carbonara', parentIndex: 3, title: 'Pepper oil', status: 'published', tags: [], bodyOffset: 20,
    recipe: { ingredients: [], cookware: [], timers: [] }
  });
  await installApi(page, {
    inputMode: 'mixed',
    files: [
      { path: 'boris.json' },
      { path: 'content/index.md' },
      { path: 'content/carbonara.cook' },
      { path: 'content/sauces/pepper-oil.cook' }
    ],
    graph: [cookGraph],
    publication: { profiles: [{ path: 'boris.json' }], proof: null },
    commands: {
      ir_build: commandResult('ir_build', {
        exit_code: 1, failure_class: 'content',
        problems: [{
          severity: 'error', code: 'EFRONTMATTER', message: 'Unknown key.', remediation: 'Remove it.',
          source_path: 'index.md', line: 1, column: 1, id: 'index', origin: 'build_report',
          position_confidence: 'exact', packet: 'code: EFRONTMATTER'
        }]
      }),
      plan: commandResult('plan', {
        publication_plan: {
          format: 'boris-publication-plan', schema_version: 1, input: 'content', input_format: 'markdown',
          publication: null, targets: [{ name: 'public', output: 'dist', public: true }]
        }
      }),
      recipe_scale: commandResult('recipe_scale', { recipe_scale_view: cookScaleView() })
    },
    recovery: [{ path: 'content/index.md', content: '# Recovered\n', fingerprint: 'd'.repeat(64) }]
  });

  // 1 launch / open project
  await expect(page.getByRole('heading', { name: 'Boris Editor', level: 1 })).toBeVisible();
  await expect(page.getByRole('status', { name: 'Connection status' })).toContainText('Connected');

  // 13 recover interrupted work before later saves clear the snapshot
  await page.getByRole('button', { name: 'Restore content/index.md', exact: true }).focus();
  await page.keyboard.press('Enter');
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Recovered unsaved work');
  await page.getByRole('button', { name: 'Save file', exact: true }).focus();
  await page.keyboard.press('Enter');
  await expect(page.getByText('Saved on disk', { exact: true })).toBeVisible();

  // 4 move between Source, Project, Problems, Preview
  for (const name of ['Project', 'Source', 'Problems', 'Preview']) {
    await page.getByRole('navigation', { name: 'Editor sections' }).getByRole('link', { name, exact: true }).focus();
    await page.keyboard.press('Enter');
  }

  // 2 create Markdown
  await page.getByRole('button', { name: 'Create file', exact: true }).focus();
  await page.keyboard.press('Enter');
  const create = page.getByRole('dialog', { name: 'Create file' });
  await expect(create.getByRole('textbox', { name: 'New file path' })).toHaveValue('content/new-page.md');
  await create.getByRole('textbox', { name: 'New file path' }).fill('content/notes.md');
  await create.getByRole('textbox', { name: 'New file path' }).press('Enter');
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Created content/notes.md.');

  // 3 create Cooklang
  await page.getByRole('button', { name: 'Create file', exact: true }).focus();
  await page.keyboard.press('Enter');
  await create.getByRole('textbox', { name: 'New file path' }).fill('content/new-recipe.cook');
  await create.getByRole('textbox', { name: 'New file path' }).press('Enter');
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Created content/new-recipe.cook.');

  // 5 edit frontmatter in the native textarea
  await page.getByRole('button', { name: 'content/index.md', exact: true }).focus();
  await page.keyboard.press('Enter');
  const editor = page.getByRole('textbox', { name: 'Source for content/index.md' });
  await editor.fill('---\nid: index\ntitle: Home\n---\n# Home\n');
  await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();
  await page.getByRole('button', { name: 'Save file', exact: true }).focus();
  await page.keyboard.press('Enter');
  await expect(page.getByText('Saved on disk', { exact: true })).toBeVisible();

  // 6 select a graph completion
  await page.getByLabel('Completion category', { exact: true }).selectOption('entity');
  await page.getByRole('combobox', { name: 'Filter entity', exact: true }).fill('guides');
  await expect(page.getByRole('option', { name: /guides\/intro/ }).first()).toBeVisible();
  await page.getByRole('button', { name: 'Insert selected completion', exact: true }).focus();
  await page.keyboard.press('Enter');
  await page.getByRole('button', { name: 'Save file', exact: true }).focus();
  await page.keyboard.press('Enter');
  await expect(page.getByText('Saved on disk', { exact: true })).toBeVisible();

  // 7–8 introduce a diagnostic and go to it
  await page.getByRole('button', { name: 'Build diagnostics', exact: true }).focus();
  await page.keyboard.press('Enter');
  const go = page.getByRole('button', { name: 'Go to index.md line 1 column 1', exact: true });
  await go.focus();
  await page.keyboard.press('Enter');
  await expect(editor).toBeFocused();

  // 9 save and preview
  await editor.fill('# Saved\n');
  await page.getByRole('button', { name: 'Save file', exact: true }).focus();
  await page.keyboard.press('Enter');
  await expect(page.getByText('Saved on disk', { exact: true })).toBeVisible();
  await page.getByRole('button', { name: 'Rebuild preview', exact: true }).focus();
  await page.keyboard.press('Enter');
  await expect(page.getByText(/Preview is current from a successful/)).toBeVisible();

  // 10–11 recipe facet: scale via the compiler command; related recipe is reachable
  await page.getByRole('button', { name: 'content/carbonara.cook', exact: true }).focus();
  await page.keyboard.press('Enter');
  const recipe = page.locator('.recipe-pane');
  await recipe.getByRole('textbox', { name: 'Scale factor', exact: true }).focus();
  await recipe.getByRole('textbox', { name: 'Scale factor', exact: true }).fill('2');
  const scaleRequest = page.waitForRequest('**/api/commands/run');
  await recipe.getByRole('button', { name: 'Scale recipe', exact: true }).focus();
  await page.keyboard.press('Enter');
  expect((await scaleRequest).postDataJSON()).toMatchObject({
    mode: 'recipe_scale', recipe_scale_id: 'carbonara', recipe_scale_factor: '2'
  });
  await expect(recipe).toContainText('400 g → 800 g');
  await recipe.getByRole('button', { name: 'Reset scale', exact: true }).focus();
  await page.keyboard.press('Enter');
  await expect(recipe).not.toContainText('400 g → 800 g');
  await recipe.getByRole('button', { name: 'Go to recipe sauces/pepper-oil', exact: true }).focus();
  await page.keyboard.press('Enter');
  await expect(page.getByRole('textbox', { name: 'Source for content/sauces/pepper-oil.cook' })).toBeVisible();

  // 12 publication plan
  const planRequest = page.waitForRequest('**/api/commands/run');
  await page.getByRole('button', { name: 'Run publication plan', exact: true }).focus();
  await page.keyboard.press('Enter');
  expect((await planRequest).postDataJSON()).toMatchObject({ mode: 'plan', profile: 'boris.json' });
  await expect(page.locator('#publication')).toContainText('Normalized plan');

  // 14 dirty buffer is visible; close is the browser beforeunload + recovery
  await page.getByRole('textbox', { name: 'Source for content/sauces/pepper-oil.cook' }).fill('# Still dirty\n');
  await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();
});

test('stale graph.json stays in the shell and names Build diagnostics (#418 M11)', async ({ page }) => {
  await installApi(page, {
    graph: [{ graph: null, graph_status: 'unsupported' }]
  });
  await expect(page.getByRole('status', { name: 'Graph status' })).toContainText('stale or unsupported');
  await expect(page.getByRole('status', { name: 'Graph status' })).toContainText('Build diagnostics');
  await expect(page.getByRole('heading', { name: 'Boris Editor', level: 1 })).toBeVisible();
});

test('stale completion.json keeps the frontmatter schema and names rebuild (#418 M11)', async ({ page }) => {
  await installApi(page, {
    authoring: [{
      ...authoringPayload(false),
      completion_status: 'unsupported'
    }]
  });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await expect(page.getByText(/stale or unsupported/)).toBeVisible();
  await expect(page.getByText('Frontmatter field bounds from Boris schema')).toBeVisible();
});

test('opening a file over 8 MiB names the editor bound (#418 M11)', async ({ page }) => {
  await installApi(page, { openError: { error: 'payload_too_large' } });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('8 MiB editor bound');
});

test('saving a file over 8 MiB keeps the buffer and names the bound (#418 M11)', async ({ page }) => {
  await installApi(page, { saveError: { error: 'payload_too_large' } });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Too big\n');
  await page.getByRole('button', { name: 'Save file', exact: true }).focus();
  await page.keyboard.press('Enter');
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('8 MiB editor bound');
  await expect(page.getByText('Unsaved changes', { exact: true })).toBeVisible();
});

test('a terminated Boris command stays retryable (#418 M11)', async ({ page }) => {
  await installApi(page, {
    commandByCall: [
      commandResult('validate', { exit_code: null, failure_class: 'terminated' }),
      commandResult('validate')
    ]
  });
  await page.getByRole('button', { name: 'Validate project', exact: true }).focus();
  await page.keyboard.press('Enter');
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Process terminated');
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Run the same command again');
  await page.getByRole('button', { name: 'Validate project', exact: true }).focus();
  await page.keyboard.press('Enter');
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Success');
});

test('compiler version names the supported IR range (#418 M11)', async ({ page }) => {
  await installApi(page, {
    version: {
      compiler_id: 'boris/2026.12.3',
      supported: { completion: [1], ir: ['0.2.0', '0.3.0', '0.4.0'], publication_plan: [1], frontmatter: [1] }
    }
  });
  await expect(page.getByText('Compiler: boris/2026.12.3; IR 0.2.0–0.4.0')).toBeVisible();
});

test('overlapping saves send one request (#418 M11)', async ({ page }) => {
  let saves = 0;
  await installApi(page);
  await page.route('**/api/files/save', async route => {
    saves += 1;
    const body = route.request().postDataJSON() as { path: string; content: string };
    await new Promise(resolve => setTimeout(resolve, 80));
    await route.fulfill({
      contentType: 'application/json',
      body: JSON.stringify({
        status: 'saved', path: body.path, content: body.content,
        fingerprint: 'c'.repeat(64), read_only: false
      })
    });
  });
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Storm\n');
  await page.keyboard.press('Control+s');
  await page.keyboard.press('Control+s');
  await expect(page.getByText('Saved on disk', { exact: true })).toBeVisible();
  expect(saves).toBe(1);
});

test('unreadable recovery snapshots are ignored without hiding the valid ones (#418 M11)', async ({ page }) => {
  await installApi(page, {
    recovery: [{ path: 'content/index.md', content: '# Recovered\n', fingerprint: 'd'.repeat(64) }],
    recoverySkipped: 1
  });
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('1 recovery snapshot was unreadable and ignored');
  await expect(page.getByRole('button', { name: 'Restore content/index.md', exact: true })).toBeVisible();
});

function manyProjectFiles(count: number): Array<{ path: string }> {
  const files = [{ path: 'boris.json' }];
  for (let index = 0; index < count; index += 1) {
    files.push({ path: `content/p${String(index).padStart(3, '0')}.md` });
  }
  return files;
}

test('large project file trees stay bounded and filterable (#418 M11)', async ({ page }) => {
  await installApi(page, { files: manyProjectFiles(250) });
  const tree = page.getByRole('navigation', { name: 'Project files' });
  await expect(page.getByRole('status', { name: 'Project files status' }))
    .toContainText('Showing 200 of 251 project files. Filter to find the rest.');
  // The cap counts files. Folder rows are disclosure controls, not files, so
  // they are counted separately and never eat into the bounded file budget.
  await expect(tree.locator('button.file-tree-file')).toHaveCount(200);
  await expect(tree.locator('button.file-tree-dir')).toHaveCount(1);
  await expect(tree.getByRole('button', { name: 'content/p249.md', exact: true })).toHaveCount(0);

  await page.getByRole('textbox', { name: 'Filter project files' }).fill('p249');
  await expect(page.getByRole('status', { name: 'Project files status' }))
    .toContainText('1 project file matches “p249”');
  await expect(tree.locator('button.file-tree-file')).toHaveCount(1);
  await page.getByRole('button', { name: 'content/p249.md', exact: true }).click();
  await expect(page.getByRole('textbox', { name: 'Source for content/p249.md' })).toBeVisible();
});

test('command palette caps unfiltered files and finds the rest by filter (#418 M11)', async ({ page }) => {
  await installApi(page, { files: manyProjectFiles(250) });
  await page.keyboard.press('Control+K');
  const palette = page.getByRole('dialog', { name: 'Commands' });
  const listbox = palette.getByRole('listbox', { name: 'Boris commands' });
  await expect(listbox.getByRole('option', { name: /Open file/ })).toHaveCount(50);
  await expect(listbox.getByRole('option', { name: /p249/ })).toHaveCount(0);

  await palette.getByRole('combobox', { name: 'Filter commands' }).fill('p249');
  await expect(listbox.getByRole('option', { name: /Open file/ })).toHaveCount(1);
  await expect(listbox.getByRole('option', { name: /p249/ })).toHaveAttribute('aria-selected', 'true');
  await palette.getByRole('combobox', { name: 'Filter commands' }).press('Enter');
  await expect(palette).toBeHidden();
  await expect(page.getByRole('textbox', { name: 'Source for content/p249.md' })).toBeVisible();
});

test('hiding the tab flushes the latest unsaved buffer (#418 M11)', async ({ page }) => {
  await installApi(page);
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  const first = page.waitForRequest('**/api/recovery/snapshot');
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# First\n');
  expect((await first).postDataJSON()).toMatchObject({ content: '# First\n' });

  const flush = page.waitForRequest(request =>
    request.url().includes('/api/recovery/snapshot')
    && (request.postDataJSON() as { content?: string }).content === '# Later\n'
  );
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Later\n');
  await page.evaluate(() => window.dispatchEvent(new Event('pagehide')));
  expect((await flush).postDataJSON()).toMatchObject({
    path: 'content/index.md', content: '# Later\n', fingerprint: 'a'.repeat(64)
  });
});

test('a dead editor host is named and tells you to restart (#418 M11)', async ({ page }) => {
  await installApi(page);
  await expect(await expandConnection(page)).toContainText('Connected to boris-editor/0.1.0.');
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.route('**/api/recovery/snapshot', route => route.abort());
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# After crash\n');
  // The chip names the failure in the live region; the rest of the sentence is
  // behind the same disclosure.
  await expect(page.getByRole('status', { name: 'Connection status' })).toContainText('Host unavailable');
  await expect(await expandConnection(page)).toContainText('Local host unavailable. Restart boris-editor.');
  await expect(page.getByRole('status', { name: 'Editing status' }))
    .toContainText('The editor host stopped');
});

test('external disk changes while dirty open the conflict dialog (#418 M11)', async ({ page }) => {
  await installApi(page);
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Mine\n');
  await page.route('**/api/files/probe', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({
      status: 'changed', path: 'content/index.md', content: '# External\n',
      fingerprint: 'b'.repeat(64), read_only: false
    })
  }));
  await page.evaluate(() => window.dispatchEvent(new Event('focus')));
  const dialog = page.getByRole('dialog', { name: 'External changes detected' });
  await expect(dialog).toBeVisible();
  await expect(dialog.getByRole('textbox', { name: 'Your unsaved version' })).toHaveValue('# Mine\n');
  await expect(dialog.getByRole('textbox', { name: 'Current disk version' })).toHaveValue('# External\n');
});

test('external delete while dirty opens the deleted-file dialog (#418 M11)', async ({ page }) => {
  await installApi(page);
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await page.getByRole('textbox', { name: 'Source for content/index.md' }).fill('# Mine\n');
  await page.route('**/api/files/probe', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({ status: 'deleted' })
  }));
  await page.evaluate(() => window.dispatchEvent(new Event('focus')));
  await expect(page.getByRole('dialog', { name: 'File deleted outside Boris Editor' })).toBeVisible();
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# Mine\n');
});

test('a clean buffer reloads when disk changes outside the editor (#418 M11)', async ({ page }) => {
  await installApi(page);
  await page.getByRole('button', { name: 'content/index.md', exact: true }).click();
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# Home\n');
  await page.route('**/api/files/probe', route => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({
      status: 'changed', path: 'content/index.md', content: '# External\n',
      fingerprint: 'b'.repeat(64), read_only: false
    })
  }));
  await page.evaluate(() => window.dispatchEvent(new Event('focus')));
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toHaveValue('# External\n');
  await expect(page.getByRole('status', { name: 'Editing status' }))
    .toContainText('Loaded external changes to content/index.md.');
  await expect(page.getByText('Saved on disk', { exact: true })).toBeVisible();
});

test('opening the project names how long connect took (#418 M11)', async ({ page }) => {
  await installApi(page);
  await expect(await expandConnection(page))
    .toContainText('Opened project in');
});

test('opening and saving a file name the wait and elapsed time (#418 M11)', async ({ page }) => {
  // No content/index.md: a default launch open would consume the wait copy
  // before this test can click a file.
  await installApi(page, {
    files: [{ path: 'boris.json' }, { path: 'content/guides/start.md' }]
  });
  await expect(await expandConnection(page)).toContainText('Connected to boris-editor');
  // The routes stay parked on test-owned promises so the in-flight copy is
  // observable for as long as the assertions need and the resolved copy only
  // races a release the test issues itself — not a fixed clock (#1069).
  let releaseOpen!: () => void;
  let releaseSave!: () => void;
  const holdOpen = new Promise<void>(resolve => { releaseOpen = resolve; });
  const holdSave = new Promise<void>(resolve => { releaseSave = resolve; });
  await page.route('**/api/files/open', async route => {
    const { path } = route.request().postDataJSON() as { path: string };
    await holdOpen;
    await route.fulfill({
      contentType: 'application/json',
      body: JSON.stringify({
        status: 'opened', path, content: '# Home\n',
        fingerprint: 'a'.repeat(64), read_only: false
      })
    });
  });
  await page.route('**/api/files/save', async route => {
    const body = route.request().postDataJSON() as { path: string; content: string };
    await holdSave;
    await route.fulfill({
      contentType: 'application/json',
      body: JSON.stringify({
        status: 'saved', path: body.path, content: body.content,
        fingerprint: 'c'.repeat(64), read_only: false
      })
    });
  });
  const opening = page.getByRole('button', { name: 'content/guides/start.md', exact: true }).click();
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Opening content/guides/start.md');
  await opening;
  releaseOpen();
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Opened content/guides/start.md.');
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('s)');
  await page.getByRole('textbox', { name: 'Source for content/guides/start.md' }).fill('# Wait\n');
  const saving = page.getByRole('button', { name: 'Save file', exact: true }).click();
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Saving content/guides/start.md');
  await saving;
  releaseSave();
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Saved content/guides/start.md.');
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('s)');
});

test('a Boris command names the running wait and elapsed time (#418 M11)', async ({ page }) => {
  await installApi(page);
  await page.route('**/api/commands/run', async route => {
    const { mode } = route.request().postDataJSON() as { mode: string };
    await new Promise(resolve => setTimeout(resolve, 80));
    await route.fulfill({
      contentType: 'application/json',
      body: JSON.stringify(commandResult(mode))
    });
  });
  const running = page.getByRole('button', { name: 'Validate project', exact: true }).click();
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Running Validate project');
  await running;
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('Validate project finished: Success');
  await expect(page.getByRole('status', { name: 'Boris command status' })).toContainText('s)');
});

test('launching with an open= fragment lands the editor on that file (#649 A15)', async ({ page }) => {
  const openRequestPromise = page.waitForRequest('**/api/files/open');
  await installApi(page, { hash: '/#token=test-session-token&open=content/index.md' });
  const openRequest = await openRequestPromise;
  expect(openRequest.postDataJSON()).toEqual({ path: 'content/index.md' });
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Opened content/index.md.');
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();
});

test('launching with an unsafe open= fragment never reaches the host (#649 A15)', async ({ page }) => {
  const openRequests: string[] = [];
  page.on('request', request => {
    if (request.url().includes('/api/files/open')) openRequests.push(request.url());
  });
  await installApi(page, { hash: '/#token=test-session-token&open=dist/index.html' });
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Launch open path ignored');
  expect(openRequests).toHaveLength(0);
  await page.goto('/#token=test-session-token&open=../secret');
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Launch open path ignored');
  expect(openRequests).toHaveLength(0);
});

test('launching with a missing open= file surfaces the host failure (#649 A15)', async ({ page }) => {
  await installApi(page, {
    hash: '/#token=test-session-token&open=content/nope.md',
    openError: { error: 'file_not_found' }
  });
  await expect(page.getByRole('status', { name: 'Editing status' })).toContainText('Could not open content/nope.md');
});

test('cold launch without open= opens content/index.md (#975)', async ({ page }) => {
  const openRequestPromise = page.waitForRequest('**/api/files/open');
  await installApi(page);
  expect((await openRequestPromise).postDataJSON()).toEqual({ path: 'content/index.md' });
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();
});

test('cold launch restores last_open when it is still in the file list (#975)', async ({ page }) => {
  const openRequestPromise = page.waitForRequest('**/api/files/open');
  await installApi(page, {
    files: [{ path: 'boris.json' }, { path: 'content/index.md' }, { path: 'content/guides/start.md' }],
    lastOpen: 'content/guides/start.md'
  });
  expect((await openRequestPromise).postDataJSON()).toEqual({ path: 'content/guides/start.md' });
  await expect(page.getByRole('textbox', { name: 'Source for content/guides/start.md' })).toBeVisible();
});

test('open= wins over last_open (#975)', async ({ page }) => {
  const openRequestPromise = page.waitForRequest('**/api/files/open');
  await installApi(page, {
    hash: '/#token=test-session-token&open=content/index.md',
    files: [{ path: 'boris.json' }, { path: 'content/index.md' }, { path: 'content/guides/start.md' }],
    lastOpen: 'content/guides/start.md'
  });
  expect((await openRequestPromise).postDataJSON()).toEqual({ path: 'content/index.md' });
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();
});

test('unsafe last_open is ignored and content/index.md opens instead (#975)', async ({ page }) => {
  const openRequestPromise = page.waitForRequest('**/api/files/open');
  await installApi(page, { lastOpen: 'dist/index.html' });
  expect((await openRequestPromise).postDataJSON()).toEqual({ path: 'content/index.md' });
  await expect(page.getByRole('textbox', { name: 'Source for content/index.md' })).toBeVisible();
});

test('existing dist preview state shows the iframe at connect (#975)', async ({ page }) => {
  await installApi(page, {
    previewState: {
      phase: 'stale',
      generation: 0,
      exit_code: null,
      used_stderr_fallback: false,
      message: 'Showing existing preview output from an earlier build; rebuild to refresh.',
      preview_url: 'https://preview.invalid/?token=test'
    }
  });
  await expect(page.locator('.preview-state')).toContainText('Showing existing preview output');
  await expect(page.getByTitle('Boris site preview')).toBeVisible();
  await expect(page.getByText('No valid Boris preview output is available yet.')).toHaveCount(0);
});
