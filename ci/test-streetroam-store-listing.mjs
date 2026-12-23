import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { mock, test } from 'node:test';
import { ensureVersion, listing, replaceVersion, siteUrl, writeListing } from './streetroam-store-listing.mjs';

test('listing fits App Store limits for every locale', async () => {
  const { locales, reviewNotes } = await listing();
  assert.deepEqual(Object.keys(locales).sort(), ['de-DE', 'en-US', 'es-ES', 'es-MX', 'fr-CA', 'fr-FR', 'it', 'ja', 'ko',
    'pt-BR', 'pt-PT', 'zh-Hans', 'zh-Hant']);
  for (const [locale, entry] of Object.entries(locales)) {
    assert.ok(entry.name.length <= 30 && entry.subtitle.length <= 30, locale);
    assert.ok(entry.keywords.length <= 100 && !entry.keywords.includes(', '), locale);
    assert.ok(entry.promotionalText.length <= 170 && entry.description.length <= 4000, locale);
    assert.ok(entry.whatsNew.length <= 4000, locale);
    assert.equal(typeof entry.site, 'string', locale);
  }
  assert.ok(reviewNotes.length <= 4000);
});

test('creates the version only when nothing is editable', async () => {
  const calls = [];
  const request = async (method, path, { data } = {}) => {
    calls.push(method + ' ' + path);
    if (method === 'GET') return { data: [{ id: 'old', attributes: { versionString: '1.2', appVersionState: 'READY_FOR_DISTRIBUTION' } }] };
    assert.equal(data.attributes.versionString, '2.0');
    return { data: { id: 'new' } };
  };
  assert.equal(await ensureVersion(request, '2.0', () => {}), 'new');
  assert.deepEqual(calls, ['GET apps/6837998741/appStoreVersions', 'POST appStoreVersions']);
  await assert.rejects(ensureVersion(request, '1.2', () => {}), /not editable/);
});

/** App Store Connect with one version; a withdrawn one becomes editable after `delay` looks. */
function store(state, versionString, submissions = 1, delay = 1) {
  const version = { id: 'v', attributes: { versionString, appVersionState: state } };
  const changes = [];
  let withdrawn = false;
  const request = async (method, path, { data } = {}) => {
    if (method === 'GET' && path === 'reviewSubmissions') return { data: Array.from({ length: submissions }, (_, i) => ({ id: `s${i}` })) };
    if (method === 'GET') {
      if (withdrawn && delay-- <= 0) version.attributes.appVersionState = 'DEVELOPER_REJECTED';
      return { data: [structuredClone(version)] };
    }
    changes.push([method, path, data.attributes]);
    if (path.startsWith('reviewSubmissions/')) withdrawn = true;
    return { data: { id: 'new' } };
  };
  return { request, changes };
}
const quiet = () => {};
const noPause = async () => {};

test('withdraws the version in review and renames it', async () => {
  const { request, changes } = store('WAITING_FOR_REVIEW', '2.5');
  assert.equal(await replaceVersion(request, '2.6', quiet, noPause), 'v');
  assert.deepEqual(changes, [['PATCH', 'reviewSubmissions/s0', { canceled: true }],
    ['PATCH', 'appStoreVersions/v', { versionString: '2.6' }]]);
});

test('creates the version when the older one is already live', async () => {
  const { request, changes } = store('READY_FOR_DISTRIBUTION', '2.5', 0);
  assert.equal(await replaceVersion(request, '2.6', quiet, noPause), 'new');
  assert.deepEqual(changes.map(change => change.slice(0, 2)), [['POST', 'appStoreVersions']]);
});

test('leaves a version in review alone when it is not older, or does not come back', async () => {
  const same = store('IN_REVIEW', '2.6');
  await assert.rejects(replaceVersion(same.request, '2.6', quiet, noPause), /not an older one/);
  assert.deepEqual(same.changes, []);
  const stuck = store('WAITING_FOR_REVIEW', '2.5', 1, 100);
  await assert.rejects(replaceVersion(stuck.request, '2.6', quiet, noPause), /has not finished/);
});

test('writes texts, replaces iPhone screenshots and adds missing locales', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'shots-'));
  const data = await listing();
  for (const locale of Object.keys(data.locales)) {
    await mkdir(join(dir, locale));
    await writeFile(join(dir, locale, '1.png'), 'png');
  }
  t.mock.method(globalThis, 'fetch', async () => new Response(null, { status: 200 }));
  const changes = [];
  const request = async (method, path, { data: body } = {}) => {
    if (method !== 'GET') changes.push([method, path, body]);
    switch (method + ' ' + path) {
      case 'GET apps/6837998741/appStoreVersions':
        return { data: [{ id: 'v2', attributes: { versionString: '2.0', appVersionState: 'PREPARE_FOR_SUBMISSION' } }] };
      case 'GET apps/6837998741/appInfos':
        return { data: [{ id: 'liveInfo', attributes: { state: 'READY_FOR_DISTRIBUTION' } }, { id: 'info', attributes: { state: 'PREPARE_FOR_SUBMISSION' } }] };
      case 'GET appInfos/info/appInfoLocalizations':
        return { data: [{ id: 'i-zh', attributes: { locale: 'zh-Hans', privacyPolicyUrl: 'https://site.invalid/s/zh-hans/privacy/' } },
          { id: 'i-gb', attributes: { locale: 'en-GB' } }] };
      case 'GET appStoreVersions/v2/appStoreVersionLocalizations':
        return { data: [{ id: 'l-zh', attributes: { locale: 'zh-Hans', supportUrl: 'https://site.invalid/s/zh-hans/support/' } }] };
      case 'GET appStoreVersions/v2/appStoreReviewDetail':
        return { data: { id: 'rd' } };
    }
    if (method === 'GET' && path.endsWith('/appScreenshotSets')) return { data: [{ id: 'old-' + path, attributes: { screenshotDisplayType: 'APP_IPHONE_65' } }] };
    if (method === 'GET' && path.endsWith('/appPreviewSets')) return { data: [] };
    if (method === 'POST' && path === 'appScreenshots') return { data: { id: 'shot', attributes: { uploadOperations: [
      { method: 'PUT', url: 'https://storage.invalid', offset: 0, length: 3 }] } } };
    if (method === 'POST') return { data: { id: 'new-' + (body.attributes.locale ?? 'set') } };
    if (method === 'PATCH' || method === 'DELETE') return undefined;
    throw new Error('Unexpected ' + method + ' ' + path);
  };
  await writeListing(request, '2.0', dir, data, () => {});
  const names = Object.fromEntries(changes.filter(([m, p]) => p.startsWith('appInfoLocalizations')).map(([m, p, b]) => [b.attributes.locale ?? p, b.attributes.name]));
  assert.equal(names['appInfoLocalizations/i-zh'], data.locales['zh-Hans'].name);
  assert.equal(names['appInfoLocalizations/i-gb'], data.locales['en-US'].name);
  assert.equal(names.ko, data.locales.ko.name);
  const created = changes.filter(([m, p]) => m === 'POST' && p === 'appStoreVersionLocalizations');
  const count = Object.keys(data.locales).length;
  assert.equal(created.length, count - 1);
  const support = Object.fromEntries(created.map(([, , b]) => [b.attributes.locale, b.attributes.supportUrl]));
  assert.equal(support['pt-BR'], 'https://site.invalid/s/pt-br/support/');
  assert.equal(support['en-US'], 'https://site.invalid/s/support/');
  assert.equal(support['es-MX'], 'https://site.invalid/s/es-419/support/');
  const privacy = Object.fromEntries(changes.filter(([m, p]) => p.startsWith('appInfoLocalizations'))
    .map(([m, p, b]) => [b.attributes.locale ?? p, b.attributes.privacyPolicyUrl]));
  assert.equal(privacy['appInfoLocalizations/i-gb'], 'https://site.invalid/s/privacy/');
  assert.equal(privacy['fr-CA'], 'https://site.invalid/s/fr/privacy/');
  assert.equal(changes.filter(([m, p]) => m === 'DELETE' && p.startsWith('appScreenshotSets/')).length, count);
  assert.equal(changes.filter(([m, p]) => m === 'PATCH' && p === 'appScreenshots/shot').length, count);
  assert.equal(changes.at(-1)[1], 'appStoreReviewDetails/rd');
});

test('support site URLs follow the locale', () => {
  assert.equal(siteUrl('https://a.invalid/x/zh-hans/support/', 'de'), 'https://a.invalid/x/de/support/');
  assert.equal(siteUrl('https://a.invalid/x/privacy', 'pt-pt'), 'https://a.invalid/x/pt-pt/privacy/');
  assert.equal(siteUrl('https://a.invalid/x/ko/support/', ''), 'https://a.invalid/x/support/');
  assert.equal(siteUrl('https://other.invalid/help', 'fr'), 'https://other.invalid/help');
  assert.equal(siteUrl(undefined, 'fr'), undefined);
});
