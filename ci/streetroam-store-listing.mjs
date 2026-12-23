// App Store listing for the editable iOS version: create the version, then write names, texts, review notes
// and 6.9-inch screenshots per locale from ci/store-listing/listing.json.
//   node ci/streetroam-store-listing.mjs version            (env RELEASE_VERSION)
//   node ci/streetroam-store-listing.mjs replace            (env RELEASE_VERSION; withdraws the version in review first)
//   node ci/streetroam-store-listing.mjs listing SHOTS_DIR  (env RELEASE_VERSION; SHOTS_DIR/<locale>/<n>.png)
import { createHash } from 'node:crypto';
import { readFile, readdir } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { appleClient } from './streetroam-upload.mjs';

const app = '6837998741';
const editable = new Set(['PREPARE_FOR_SUBMISSION', 'DEVELOPER_REJECTED', 'REJECTED', 'METADATA_REJECTED']);
const live = new Set(['READY_FOR_SALE', 'READY_FOR_DISTRIBUTION', 'PROCESSING_FOR_DISTRIBUTION']);
export const displayType = 'APP_IPHONE_67';
const fail = message => { throw new Error(message); };
const stateOf = row => row.attributes.appVersionState ?? row.attributes.appStoreState ?? row.attributes.state;

export async function listing() {
  return JSON.parse(await readFile(new URL('./store-listing/listing.json', import.meta.url), 'utf8'));
}

async function versions(request) {
  return (await request('GET', `apps/${app}/appStoreVersions`, { query: {
    'filter[platform]': 'IOS', 'fields[appStoreVersions]': 'versionString,appVersionState,appStoreState,platform',
    limit: '200' } })).data;
}

/** Returns the editable iOS version `version`, creating it when no other version is editable. */
export async function ensureVersion(request, version, log = console.log) {
  const all = await versions(request);
  const drafts = all.filter(row => editable.has(stateOf(row)));
  if (drafts.length > 1) fail('More than one editable iOS version exists.');
  if (drafts.length === 1) {
    if (drafts[0].attributes.versionString !== version) {
      fail(`Editable version is ${drafts[0].attributes.versionString}, not ${version}.`);
    }
    log(`App Store version ${version} is already editable.`);
    return drafts[0].id;
  }
  if (all.some(row => row.attributes.versionString === version)) fail(`Version ${version} exists and is not editable.`);
  const created = (await request('POST', 'appStoreVersions', { data: { type: 'appStoreVersions',
    attributes: { platform: 'IOS', versionString: version },
    relationships: { app: { data: { type: 'apps', id: app } } } } })).data;
  log(`Created App Store version ${version}.`);
  return created.id;
}

/**
 * Withdraws the version that is waiting for or in review, if any, and turns it into `version`.
 * When that version went live in the meantime there is nothing to withdraw and `version` is created.
 */
export async function replaceVersion(request, version, log = console.log, pause = () => new Promise(done => setTimeout(done, 10_000))) {
  const older = name => name.localeCompare(version, 'en', { numeric: true }) < 0;
  const open = (await request('GET', 'reviewSubmissions', { query: {
    'filter[app]': app, 'filter[platform]': 'IOS', 'filter[state]': 'WAITING_FOR_REVIEW,IN_REVIEW', limit: '200' } })).data;
  if (open.length > 1) fail('More than one review submission is open.');
  if (open.length === 1) {
    const waiting = (await versions(request)).filter(row => ['WAITING_FOR_REVIEW', 'IN_REVIEW'].includes(stateOf(row)));
    if (waiting.length !== 1 || !older(waiting[0].attributes.versionString)) fail('The version in review is not an older one.');
    await request('PATCH', `reviewSubmissions/${open[0].id}`, { data: {
      type: 'reviewSubmissions', id: open[0].id, attributes: { canceled: true } } });
    log(`Withdrew ${waiting[0].attributes.versionString} from App Review.`);
    for (let tries = 0; ; tries += 1) {
      const row = (await versions(request)).find(item => item.id === waiting[0].id);
      if (row && editable.has(stateOf(row))) break;
      if (tries === 18) fail('Apple has not finished withdrawing the version.');
      await pause();
    }
  }
  const drafts = (await versions(request)).filter(row => editable.has(stateOf(row)));
  if (drafts.length === 1 && older(drafts[0].attributes.versionString)) {
    await request('PATCH', `appStoreVersions/${drafts[0].id}`, { data: {
      type: 'appStoreVersions', id: drafts[0].id, attributes: { versionString: version } } });
    log(`Renamed App Store version ${drafts[0].attributes.versionString} to ${version}.`);
    return drafts[0].id;
  }
  return ensureVersion(request, version, log);
}

async function editableVersion(request, version) {
  const drafts = (await versions(request)).filter(row => editable.has(stateOf(row)));
  if (drafts.length !== 1 || drafts[0].attributes.versionString !== version) {
    fail(`Expected exactly one editable iOS version ${version}.`);
  }
  return drafts[0].id;
}

async function editableAppInfo(request) {
  const infos = (await request('GET', `apps/${app}/appInfos`, { query: { limit: '200' } })).data;
  const open = infos.filter(row => !live.has(stateOf(row)));
  if (open.length !== 1) fail('Expected exactly one editable app info.');
  return open[0].id;
}

const siteFolders = 'zh-hans|zh-hant|ja|ko|fr|de|es|es-419|it|pt-br|pt-pt';
const sitePage = new RegExp(`^(https://.+?/)(?:(?:${siteFolders})/)?(support|privacy)/?$`);

/** Points a support or privacy URL of the support site at the page in the locale's language (`site` in listing.json). */
export function siteUrl(url, site) {
  const match = typeof url === 'string' && typeof site === 'string' ? url.match(sitePage) : null;
  return match ? `${match[1]}${site ? site + '/' : ''}${match[2]}/` : url;
}

/** Writes one localized resource per locale; locales missing from listing.json get the en-US text. */
async function writeLocales(request, rows, locales, type, attributesFor, create) {
  const byLocale = new Map(rows.map(row => [row.attributes.locale, row]));
  const result = new Map();
  for (const [locale, row] of byLocale) {
    const attributes = attributesFor(locales[locale] ?? locales['en-US'], row);
    await request('PATCH', `${type}/${row.id}`, { data: { type, id: row.id, attributes } });
    result.set(locale, row.id);
  }
  for (const locale of Object.keys(locales)) {
    if (byLocale.has(locale)) continue;
    const created = (await request('POST', type, { data: create(locale, attributesFor(locales[locale], null)) })).data;
    result.set(locale, created.id);
  }
  return result;
}

async function uploadScreenshot(request, setId, file) {
  const bytes = await readFile(file);
  const name = file.split('/').pop();
  const shot = (await request('POST', 'appScreenshots', { data: { type: 'appScreenshots',
    attributes: { fileName: name, fileSize: bytes.length },
    relationships: { appScreenshotSet: { data: { type: 'appScreenshotSets', id: setId } } } } })).data;
  for (const op of shot.attributes.uploadOperations ?? []) {
    const headers = new Headers((op.requestHeaders ?? []).map(({ name, value }) => [name, value]));
    const response = await fetch(op.url, { method: op.method, headers,
      body: bytes.subarray(op.offset, op.offset + op.length), redirect: 'error', signal: AbortSignal.timeout(120_000) });
    if (!response.ok) fail(`Screenshot storage PUT returned HTTP ${response.status}.`);
    await response.body?.cancel();
  }
  await request('PATCH', `appScreenshots/${shot.id}`, { data: { type: 'appScreenshots', id: shot.id,
    attributes: { uploaded: true, sourceFileChecksum: createHash('md5').update(bytes).digest('hex') } } });
}

/** Replaces every iPhone screenshot set and preview of a version localization with the new 6.9-inch shots. */
async function replaceScreenshots(request, localizationId, files, log) {
  const sets = (await request('GET', `appStoreVersionLocalizations/${localizationId}/appScreenshotSets`, {
    query: { limit: '200' } })).data;
  for (const set of sets) {
    if (set.attributes.screenshotDisplayType.startsWith('APP_IPHONE')) await request('DELETE', `appScreenshotSets/${set.id}`);
  }
  const previews = (await request('GET', `appStoreVersionLocalizations/${localizationId}/appPreviewSets`, {
    query: { limit: '200' } })).data;
  for (const set of previews) {
    if (set.attributes.previewType.startsWith('IPHONE')) await request('DELETE', `appPreviewSets/${set.id}`);
  }
  const set = (await request('POST', 'appScreenshotSets', { data: { type: 'appScreenshotSets',
    attributes: { screenshotDisplayType: displayType },
    relationships: { appStoreVersionLocalization: { data: { type: 'appStoreVersionLocalizations', id: localizationId } } } } })).data;
  for (const file of files) await uploadScreenshot(request, set.id, file);
  log(`Uploaded ${files.length} screenshots.`);
}

export async function writeListing(request, version, shotsDir, data, log = console.log) {
  const { locales, reviewNotes } = data;
  const versionId = await editableVersion(request, version);

  const infoId = await editableAppInfo(request);
  const infoRows = (await request('GET', `appInfos/${infoId}/appInfoLocalizations`, { query: { limit: '200' } })).data;
  const privacy = infoRows.find(row => row.attributes.privacyPolicyUrl)?.attributes.privacyPolicyUrl;
  await writeLocales(request, infoRows, locales, 'appInfoLocalizations',
    (entry, row) => ({ name: entry.name, subtitle: entry.subtitle,
      privacyPolicyUrl: siteUrl(row?.attributes.privacyPolicyUrl ?? privacy, entry.site) }),
    (locale, attributes) => ({ type: 'appInfoLocalizations', attributes: { locale, ...attributes },
      relationships: { appInfo: { data: { type: 'appInfos', id: infoId } } } }));
  log('Wrote names and subtitles for ' + [...new Set([...infoRows.map(r => r.attributes.locale), ...Object.keys(locales)])].join(', '));

  const versionRows = (await request('GET', `appStoreVersions/${versionId}/appStoreVersionLocalizations`, {
    query: { limit: '200' } })).data;
  const support = versionRows.find(row => row.attributes.supportUrl)?.attributes;
  const written = await writeLocales(request, versionRows, locales, 'appStoreVersionLocalizations',
    (entry, row) => ({ description: entry.description, keywords: entry.keywords, promotionalText: entry.promotionalText,
      whatsNew: entry.whatsNew, supportUrl: siteUrl(row?.attributes.supportUrl ?? support?.supportUrl, entry.site) }),
    (locale, attributes) => ({ type: 'appStoreVersionLocalizations', attributes: { locale, ...attributes,
      marketingUrl: support?.marketingUrl ?? undefined },
      relationships: { appStoreVersion: { data: { type: 'appStoreVersions', id: versionId } } } }));

  for (const [locale, id] of written) {
    const folder = join(shotsDir, locales[locale] ? locale : 'en-US');
    const files = (await readdir(folder)).filter(name => name.endsWith('.png')).sort().map(name => join(folder, name));
    if (!files.length) fail('No screenshots for ' + locale);
    log(`${locale}: texts written.`);
    await replaceScreenshots(request, id, files, log);
  }

  let detail;
  try { detail = (await request('GET', `appStoreVersions/${versionId}/appStoreReviewDetail`)).data; }
  catch (error) { if (error.status !== 404) throw error; }
  if (detail) {
    await request('PATCH', `appStoreReviewDetails/${detail.id}`, { data: { type: 'appStoreReviewDetails', id: detail.id,
      attributes: { notes: reviewNotes, demoAccountRequired: false } } });
    log('Updated App Review notes.');
  } else {
    log('No App Review detail on this version yet; notes left unchanged.');
  }
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  const [mode, shots] = process.argv.slice(2);
  const version = process.env.RELEASE_VERSION ?? '';
  if (!/^\d+(?:\.\d+){0,2}$/.test(version)) fail('Invalid version.');
  const request = appleClient(process.env);
  if (mode === 'version') await ensureVersion(request, version);
  else if (mode === 'replace') await replaceVersion(request, version);
  else if (mode === 'listing' && shots) await writeListing(request, version, shots, await listing());
  else fail('usage: version | replace | listing SHOTS_DIR');
}
