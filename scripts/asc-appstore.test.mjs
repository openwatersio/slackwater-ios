import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';

// Run the real CLI with only Apple's HTTP service and polling delays replaced.
async function run(args, respond) {
  const saved = { fetch: globalThis.fetch, timeout: globalThis.setTimeout, argv: process.argv, log: console.log };
  const keys = ['ASC_KEY_ID', 'ASC_ISSUER_ID', 'ASC_KEY'];
  const env = keys.map((key) => process.env[key]);
  process.env.ASC_KEY_ID = 'TESTKEY';
  process.env.ASC_ISSUER_ID = 'test-issuer';
  process.env.ASC_KEY = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' }).privateKey.export({ type: 'pkcs8', format: 'pem' });
  const calls = [], output = [];
  globalThis.fetch = async (url, options = {}) => {
    const u = new URL(url);
    const call = { method: options.method ?? 'GET', path: u.pathname, query: u.searchParams, body: typeof options.body === 'string' ? JSON.parse(options.body) : options.body };
    calls.push(call);
    const data = call.path === '/v1/apps' ? { data: [{ id: 'app', attributes: { bundleId: 'io.openwaters.slackwater' } }] } : respond(call);
    assert.ok(data, `unexpected ${call.method} ${call.path}`);
    return new Response(JSON.stringify(data));
  };
  globalThis.setTimeout = (fn) => { queueMicrotask(fn); return 0; };
  console.log = (...parts) => output.push(parts.join(' '));
  process.argv = ['node', 'asc.mjs', ...args];
  try {
    await import(`./asc.mjs?appstore=${crypto.randomUUID()}`);
    return { calls, output };
  } finally {
    globalThis.fetch = saved.fetch;
    globalThis.setTimeout = saved.timeout;
    process.argv = saved.argv;
    console.log = saved.log;
    keys.forEach((key, i) => { if (env[i] === undefined) delete process.env[key]; else process.env[key] = env[i]; });
  }
}

const version = (state = 'PREPARE_FOR_SUBMISSION') => ({ id: 'version', attributes: { versionString: '1.15.0', appVersionState: state } });

test('highest-build counts uploads Apple is processing before TestFlight lists them', async () => {
  const { output } = await run(['highest-build'], ({ path, query }) => {
    if (path === '/v1/builds') {
      assert.equal(query.get('filter[app]'), 'app');
      return { data: [{ attributes: { version: '108' } }] };
    }
    assert.equal(path, '/v1/apps/app/buildUploads');
    if (query.has('cursor')) return { data: [
      { attributes: { cfBundleVersion: '109', state: { state: 'PROCESSING' } } },
      { attributes: { cfBundleVersion: '115', state: { state: 'FAILED' } } },
    ] };
    assert.equal(query.get('fields[buildUploads]'), 'cfBundleVersion,state');
    return {
      data: [{ attributes: { cfBundleVersion: '99', state: { state: 'COMPLETE' } } }],
      links: { next: 'https://api.appstoreconnect.apple.com/v1/apps/app/buildUploads?cursor=more' },
    };
  });
  assert.deepEqual(output, ['109']);
});

test('highest-build checks every page of listed builds and starts at zero for a new app', async () => {
  const { output } = await run(['highest-build'], ({ path, query }) => {
    if (path === '/v1/apps/app/buildUploads') return { data: [] };
    if (query.has('cursor')) return { data: [{ attributes: { version: '110' } }] };
    return { data: [{ attributes: { version: '99' } }], links: { next: '/v1/builds?filter[app]=app&cursor=more' } };
  });
  assert.deepEqual(output, ['110']);
  assert.deepEqual((await run(['highest-build'], () => ({ data: [] }))).output, ['0']);
});

test('highest-build gives Nightly the integer floor for dotted bundle versions', async () => {
  const { output } = await run(['highest-build'], ({ path }) => {
    if (path === '/v1/builds') return { data: [{ attributes: { version: '108.9' } }] };
    return { data: [{ attributes: { cfBundleVersion: '109.1.3', state: { state: 'PROCESSING' } } }] };
  });
  assert.deepEqual(output, ['109']);
});

test('highest-build refuses incomplete lookups and malformed build numbers', async () => {
  await assert.rejects(run(['highest-build'], ({ path }) => {
    if (path === '/v1/builds') return { data: [{ attributes: { version: '108' } }] };
    throw new Error('upload lookup failed');
  }), /upload lookup failed/);
  await assert.rejects(run(['highest-build'], ({ path }) => {
    if (path === '/v1/builds') return { data: [] };
    return { data: [{ id: 'bad-upload', attributes: { cfBundleVersion: '109x', state: { state: 'PROCESSING' } } }] };
  }), /invalid build number.*bad-upload.*PROCESSING/);
});

test('appstore-releases follows pagination and reads submitted and shipped versions and their attached builds', async () => {
  const { calls, output } = await run(['appstore-releases'], (c) => {
    if (c.path.endsWith('/appStoreVersions')) {
      if (c.query.has('cursor')) return { data: [version('READY_FOR_DISTRIBUTION')] };
      return {
        data: [
          { ...version('REPLACED_WITH_NEW_VERSION'), id: 'old', attributes: { versionString: '1.14.0', appVersionState: 'REPLACED_WITH_NEW_VERSION' } },
          { ...version('WAITING_FOR_REVIEW'), id: 'submitted', attributes: { versionString: '1.16.0', appVersionState: 'WAITING_FOR_REVIEW' } },
          ...['PREPARE_FOR_SUBMISSION', 'READY_FOR_REVIEW', 'REJECTED'].map(version),
        ],
        links: { next: 'https://api.appstoreconnect.apple.com/v1/apps/app/appStoreVersions?cursor=next' },
      };
    }
    if (c.path === '/v1/appStoreVersions/submitted/build') return { data: { attributes: { version: '80' } } };
    if (c.path === '/v1/appStoreVersions/old/build') return { data: { attributes: { version: '61' } } };
    if (c.path === '/v1/appStoreVersions/version/build') return { data: { attributes: { version: '74' } } };
  });
  assert.deepEqual(JSON.parse(output.join('\n')), [
    { version: '1.14.0', build: '61', state: 'REPLACED_WITH_NEW_VERSION' },
    { version: '1.16.0', build: '80', state: 'WAITING_FOR_REVIEW' },
    { version: '1.15.0', build: '74', state: 'READY_FOR_DISTRIBUTION' },
  ]);
  assert.ok(calls.every((c) => c.method === 'GET'));
});

test('appstore-releases refuses a shipped version without an attached build', async () => {
  await assert.rejects(run(['appstore-releases'], (c) => {
    if (c.path.endsWith('/appStoreVersions')) return { data: [version('READY_FOR_DISTRIBUTION')] };
    if (c.path.endsWith('/build')) return { data: null };
  }), /1.15.0.*attached build/);
});

test('appstore-releases applies the sync floor before reading legacy build relationships', async () => {
  const { output } = await run(['appstore-releases', '1.15.0'], (c) => {
    if (c.path.endsWith('/appStoreVersions')) return { data: [
      { ...version('REPLACED_WITH_NEW_VERSION'), id: 'legacy', attributes: { versionString: '1.0', appVersionState: 'REPLACED_WITH_NEW_VERSION' } },
      version('READY_FOR_DISTRIBUTION'),
    ] };
    assert.notEqual(c.path, '/v1/appStoreVersions/legacy/build', 'legacy build relationship was read');
    if (c.path.endsWith('/build')) return { data: { attributes: { version: '74' } } };
  });
  assert.deepEqual(JSON.parse(output.join('\n')), [{ version: '1.15.0', build: '74', state: 'READY_FOR_DISTRIBUTION' }]);
});

test('appstore-releases rejects a foreign pagination origin', async () => {
  await assert.rejects(run(['appstore-releases'], () => ({ data: [], links: { next: 'https://example.com/steal' } })), /pagination origin/);
});

test('a keyed prepare dry run plans app info for the version it would create', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'asc-dry-'));
  try {
    fs.mkdirSync(path.join(dir, 'iphone-6.3'));
    const png = Buffer.alloc(33);
    Buffer.from('89504e470d0a1a0a', 'hex').copy(png);
    png.writeUInt32BE(13, 8); png.write('IHDR', 12); png.writeUInt32BE(1206, 16); png.writeUInt32BE(2622, 20);
    fs.writeFileSync(path.join(dir, 'iphone-6.3', '01.png'), png);
    const { calls, output } = await run(['prepare', '1.14.0', '63', dir, '--dry-run'], (c) => {
      if (c.path.endsWith('/appStoreVersions')) return { data: [{ id: 'live', attributes: { versionString: '1.0', appVersionState: 'READY_FOR_DISTRIBUTION' } }] };
      if (c.path.endsWith('/appInfos')) return { data: [{ id: 'live-info', attributes: { state: 'READY_FOR_DISTRIBUTION' } }] };
      if (c.path === '/v1/builds') return { data: [{ id: 'build', attributes: { version: '63', processingState: 'VALID', expired: false, buildAudienceType: 'APP_STORE_ELIGIBLE' } }] };
    });
    assert.ok(calls.every((c) => c.method === 'GET'), 'dry run sent a write');
    assert.ok(output.some((line) => line.includes('POST /v1/appInfoLocalizations')));
    assert.ok(output.some((line) => line.includes('APP_IPHONE_61')));
  } finally { fs.rmSync(dir, { recursive: true }); }
});

test('localization sends each translated release note to its matching locale', async () => {
  const { calls } = await run(['localization', '1.17.0'], (c) => {
    if (c.path.endsWith('/appStoreVersions')) return { data: [
      { id: 'live', attributes: { versionString: '1.16.0', appVersionState: 'READY_FOR_DISTRIBUTION' } },
      { id: 'version', attributes: { versionString: '1.17.0', appVersionState: 'PREPARE_FOR_SUBMISSION' } },
    ] };
    if (c.path.endsWith('/appStoreVersionLocalizations')) return { data: [] };
    if (c.path === '/v1/appStoreVersionLocalizations' && c.method === 'POST') return { data: { id: 'locale' } };
  });
  const writes = calls.filter((c) => c.method === 'POST').map((c) => c.body.data.attributes);
  assert.match(writes.find((x) => x.locale === 'fr-CA').whatsNew, /^Les fenêtres d’étale/);
  assert.match(writes.find((x) => x.locale === 'es-MX').whatsNew, /^Las ventanas de estoa/);
  assert.match(writes.find((x) => x.locale === 'en-US').whatsNew, /^Slack windows/);
});

test('release can be retried after Apple starts or completes distribution', async () => {
  for (const state of ['PROCESSING_FOR_DISTRIBUTION', 'READY_FOR_DISTRIBUTION']) {
    const { calls } = await run(['release', '1.15.0', '--yes'], (c) => {
      if (c.path.endsWith('/appStoreVersions')) return { data: [version(state)] };
    });
    assert.ok(calls.every((c) => c.method === 'GET'), `${state} repeated the release request`);
  }
});

test('a manual release requests distribution and refuses an unapproved version', async () => {
  const { calls, output } = await run(['release', '1.15.0', '--yes'], (c) => {
    if (c.path.endsWith('/appStoreVersions')) return { data: [version('PENDING_DEVELOPER_RELEASE')] };
    if (c.path.endsWith('/build')) return { data: { attributes: { version: '74' } } };
    if (c.path === '/v1/appStoreVersionReleaseRequests') return { data: { id: 'release' } };
  });
  assert.equal(calls.filter((c) => c.method === 'POST').length, 1);
  assert.match(output.at(-1), /release requested/);
  await assert.rejects(run(['release', '1.15.0', '--yes'], (c) => {
    if (c.path.endsWith('/appStoreVersions')) return { data: [version()] };
  }), /PREPARE_FOR_SUBMISSION/);
});

test('screenshot processing waits through empty and incomplete responses', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'asc-shots-'));
  let polls = 0, uploads = 0;
  try {
    fs.mkdirSync(path.join(dir, 'iphone-6.9'));
    const png = Buffer.alloc(33);
    Buffer.from('89504e470d0a1a0a', 'hex').copy(png);
    png.writeUInt32BE(13, 8); png.write('IHDR', 12); png.writeUInt32BE(1320, 16); png.writeUInt32BE(2868, 20);
    for (const name of ['01.png', '02.png']) fs.writeFileSync(path.join(dir, 'iphone-6.9', name), png);
    await run(['screenshots', '1.15.0', dir], (c) => {
      if (c.path.endsWith('/appStoreVersions')) return { data: [version()] };
      if (c.path.endsWith('/appStoreVersionLocalizations')) return { data: [{ id: 'locale' }] };
      if (c.path.endsWith('/appScreenshotSets')) return { data: [{ id: 'set' }] };
      if (c.path === '/v1/appScreenshots' && c.method === 'POST') return { data: { id: `shot-${++uploads}`, attributes: { uploadOperations: [{ method: 'PUT', url: 'https://uploads.apple.com/upload', offset: 0, length: 33 }] } } };
      if (c.path === '/upload') return { data: {} };
      if (c.method === 'PATCH') return { data: {} };
      if (c.path === '/v1/appScreenshotSets/set/appScreenshots') {
        if (!uploads) return { data: [] };
        const count = Math.min(polls++, 2);
        return { data: Array.from({ length: count }, (_, i) => ({ id: `shot-${i + 1}`, attributes: { assetDeliveryState: { state: 'COMPLETE' } } })) };
      }
    });
    assert.equal(polls, 3, 'accepted an empty or partial screenshot set');
  } finally { fs.rmSync(dir, { recursive: true }); }
});


test('submission, release and accessibility require confirmation before any request', async () => {
  for (const command of ['submit', 'release', 'accessibility']) {
    await assert.rejects(run([command, '1.15.0'], () => {
      assert.fail('made a request without confirmation');
    }), /pass --yes/);
  }
  await assert.rejects(run(['version', '1.15.0', '--dryrun'], () => {
    assert.fail('made a request with an unknown flag');
  }), /unknown flag/);
});

test('comparison builds are refused before listing changes, even if attached manually', async () => {
  for (const command of ['prepare', 'attach-build']) {
    await assert.rejects(run([command, '1.15.0', '74.4.9'], () => assert.fail('unexpected request')), /TestFlight only/);
  }
  for (const command of ['submit', 'release', 'appstore-releases']) {
    await assert.rejects(run([command, '1.15.0', '--yes'], (c) => {
      assert.equal(c.method, 'GET');
      if (c.path.endsWith('/appStoreVersions')) return { data: [version(command === 'submit' ? 'PREPARE_FOR_SUBMISSION' : 'PENDING_DEVELOPER_RELEASE')] };
      if (c.path.endsWith('/build')) return { data: { attributes: { version: '74.4.9' } } };
    }), /TestFlight only/);
  }
  await assert.rejects(run(['attach-build', '1.15.0', '74'], (c) => {
    if (c.path.endsWith('/appStoreVersions')) return { data: [version()] };
    if (c.path === '/v1/builds') return { data: [{ attributes: { version: '74.4.9', processingState: 'VALID' } }] };
  }), /expected build 74, got 74.4.9/);
});

test('What to Test keeps the warning for every comparison locale, including a build without release notes', async () => {
  for (const [number, file] of [['74', 'docs/appstore.md'], ['74.4.9', '/dev/null'], ['74.4.9', 'docs/appstore.md']]) {
    const { calls } = await run(['notes', number, file], (c) => {
      if (c.path === '/v1/builds') {
        assert.equal(c.query.get('filter[version]'), number);
        return { data: [{ id: 'b', attributes: { processingState: 'VALID', version: number } }] };
      }
      if (c.method === 'PATCH') return { data: {} };
      const page = c.query.has('cursor');
      return { data: [{ id: page ? 'fr' : 'en', attributes: { locale: page ? 'fr' : 'en' } }],
        links: page ? {} : { next: c.path + '?cursor=2' } };
    });
    const writes = calls.filter((c) => c.method === 'PATCH');
    assert.equal(writes.length, 2);
    for (const write of writes) {
      const text = write.body.data.attributes.whatsNew;
      assert.ok(text.endsWith(fs.readFileSync(file, 'utf8')));
      if (number === '74') assert.equal(text, fs.readFileSync(file, 'utf8'));
      else assert.match(text, /^TestFlight only.*Stillwell.*Not for navigation/);
    }
  }
});
