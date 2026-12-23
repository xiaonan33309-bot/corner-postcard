import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { appleClient } from './streetroam-upload.mjs';

const app = '6837998741';
const editable = new Set(['PREPARE_FOR_SUBMISSION', 'DEVELOPER_REJECTED', 'REJECTED', 'METADATA_REJECTED']);

// Release notes per App Store locale come from the listing; other locales get the English text.
const listing = JSON.parse(readFileSync(new URL('./store-listing/listing.json', import.meta.url), 'utf8'));
export const whatsNew = Object.fromEntries(Object.entries(listing.locales).map(([locale, entry]) => [locale, entry.whatsNew]));

const fail = message => { throw new Error(message); };
const notesFor = locale => whatsNew[locale] ?? whatsNew[locale.split('-')[0]] ?? whatsNew['en-US'];

/** Attaches the App Store build to the editable version, writes release notes and submits it for review. */
export async function submitForReview(request, version, build, log = console.log) {
  const versions = (await request('GET', `apps/${app}/appStoreVersions`, { query: {
    'filter[platform]': 'IOS', 'fields[appStoreVersions]': 'versionString,appVersionState,appStoreState,platform', limit: '200' } })).data;
  const drafts = versions.filter(row => editable.has(row.attributes.appVersionState ?? row.attributes.appStoreState));
  if (drafts.length !== 1 || drafts[0].attributes.versionString !== version) {
    fail(`Expected exactly one editable iOS version ${version}.`);
  }
  const versionId = drafts[0].id;

  const builds = (await request('GET', 'builds', { query: {
    'filter[app]': app, 'filter[version]': build, 'filter[preReleaseVersion.version]': version,
    'filter[preReleaseVersion.platform]': 'IOS', 'fields[builds]': 'version,processingState,buildAudienceType' } })).data;
  if (builds.length !== 1) fail(`Apple has no unique build ${version} (${build}).`);
  const [candidate] = builds;
  if (candidate.attributes.processingState !== 'VALID') fail(`Build ${version} (${build}) is not processed yet.`);
  if (candidate.attributes.buildAudienceType !== 'APP_STORE_ELIGIBLE') fail(`Build ${version} (${build}) is not App Store eligible.`);

  await request('PATCH', `appStoreVersions/${versionId}/relationships/build`, { data: { type: 'builds', id: candidate.id } });
  log(`Selected build ${version} (${build}) for App Store version ${version}.`);

  const localizations = (await request('GET', `appStoreVersions/${versionId}/appStoreVersionLocalizations`, { query: {
    'fields[appStoreVersionLocalizations]': 'locale,whatsNew', limit: '200' } })).data;
  if (!localizations.length) fail('The editable version has no localizations.');
  for (const row of localizations) {
    await request('PATCH', `appStoreVersionLocalizations/${row.id}`, { data: {
      type: 'appStoreVersionLocalizations', id: row.id, attributes: { whatsNew: notesFor(row.attributes.locale) } } });
    log(`Wrote release notes for ${row.attributes.locale}.`);
  }

  const open = (await request('GET', 'reviewSubmissions', { query: {
    'filter[app]': app, 'filter[platform]': 'IOS', 'filter[state]': 'READY_FOR_REVIEW', limit: '200' } })).data;
  if (open.length > 1) fail('More than one open review submission exists.');
  const submission = open[0] ?? (await request('POST', 'reviewSubmissions', { data: {
    type: 'reviewSubmissions', attributes: { platform: 'IOS' },
    relationships: { app: { data: { type: 'apps', id: app } } } } })).data;
  const items = (await request('GET', `reviewSubmissions/${submission.id}/items`, { query: {
    include: 'appStoreVersion', limit: '200' } })).data;
  const hasVersion = items.some(item => item.relationships?.appStoreVersion?.data?.id === versionId);
  if (!hasVersion) {
    await request('POST', 'reviewSubmissionItems', { data: { type: 'reviewSubmissionItems', relationships: {
      reviewSubmission: { data: { type: 'reviewSubmissions', id: submission.id } },
      appStoreVersion: { data: { type: 'appStoreVersions', id: versionId } } } } });
  }
  await request('PATCH', `reviewSubmissions/${submission.id}`, { data: {
    type: 'reviewSubmissions', id: submission.id, attributes: { submitted: true } } });
  log(`Submitted StreetRoam ${version} (${build}) for App Review.`);
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  const { RELEASE_VERSION: version, BUILD: build } = process.env;
  if (!/^\d+(?:\.\d+){0,2}$/.test(version ?? '') || !/^[1-9][0-9]{0,3}$/.test(build ?? '')) fail('Invalid version or build.');
  await submitForReview(appleClient(process.env), version, build);
}
