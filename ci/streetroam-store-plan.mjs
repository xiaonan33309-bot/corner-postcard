import { appendFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const appId = '6837998741';
const bundleId = 'dev.streetroam.walk';
const origin = 'https://api.appstoreconnect.apple.com';
const editableStates = new Set(['PREPARE_FOR_SUBMISSION', 'DEVELOPER_REJECTED', 'REJECTED', 'METADATA_REJECTED']);

async function inventory(request, path, type, filters) {
  const query = { ...filters, limit: '200' };
  const seen = new Set();
  const result = [];
  for (;;) {
    const page = await request('GET', path, { query: { ...query } });
    if (!Array.isArray(page?.data) || !page.data.every(row => row?.type === type && row.id && row.attributes)) {
      throw new Error('Apple returned an incomplete ' + type + ' inventory.');
    }
    result.push(...page.data);
    if (!page.links?.next) return result;
    // Keep the original app/platform filters and endpoint even if a next link is malformed.
    const next = new URL(page.links.next);
    const cursor = next.searchParams.get('cursor');
    if (next.origin !== origin || next.pathname !== '/v1/' + path || !cursor || seen.has(cursor)) {
      throw new Error('Apple returned an invalid ' + type + ' pagination cursor.');
    }
    seen.add(cursor);
    query.cursor = cursor;
  }
}

function buildNumber(value) {
  if (typeof value !== 'string' || value !== value.trim() || !/^\d{1,4}$/.test(value)) {
    throw new Error('An existing iOS build number cannot be ordered within the signing range.');
  }
  return Number(value);
}

async function verifyApp(request) {
  const app = (await request('GET', 'apps/' + appId, { query: { 'fields[apps]': 'bundleId' } })).data;
  if (app?.type !== 'apps' || app.id !== appId || app.attributes?.bundleId !== bundleId) {
    throw new Error('Apple did not return the expected StreetRoam app.');
  }
}

export async function storePlan(request) {
  await verifyApp(request);
  const versions = await inventory(request, 'apps/' + appId + '/appStoreVersions', 'appStoreVersions', {
    'filter[platform]': 'IOS',
  });
  const drafts = versions.filter(({ attributes: a }) => {
    const state = a.appVersionState ?? a.appStoreState;
    if (a.platform !== 'IOS' || typeof state !== 'string' || !state) {
      throw new Error('Apple did not identify an iOS version and its submission state.');
    }
    return editableStates.has(state);
  });
  if (drafts.length !== 1) throw new Error('Expected exactly one editable iOS App Store version.');
  const version = drafts[0].attributes.versionString;
  if (typeof version !== 'string' || version !== version.trim() || !/^\d+(?:\.\d+){0,2}$/.test(version)) {
    throw new Error('The editable App Store version does not have a numeric marketing version.');
  }
  return { version, build: await nextIOSBuild(request) };
}

async function nextIOSBuild(request) {
  const builds = await inventory(request, 'builds', 'builds', {
    'filter[app]': appId, 'filter[preReleaseVersion.platform]': 'IOS', 'fields[builds]': 'version',
  });
  const uploads = await inventory(request, 'apps/' + appId + '/buildUploads', 'buildUploads', {
    'filter[platform]': 'IOS', 'fields[buildUploads]': 'platform,cfBundleVersion',
  });
  let highest = 5;
  for (const { attributes } of builds) highest = Math.max(highest, buildNumber(attributes.version));
  for (const { attributes } of uploads) {
    if (attributes.platform !== 'IOS') throw new Error('Apple returned an upload for a different platform.');
    highest = Math.max(highest, buildNumber(attributes.cfBundleVersion));
  }
  if (highest === 9999) throw new Error('No higher four-digit signing build number is available.');
  return String(highest + 1);
}

export async function internalBuildNumber(request) {
  await verifyApp(request);
  return nextIOSBuild(request);
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  try {
    if (!process.env.GITHUB_OUTPUT) throw new Error('Expected a GitHub Actions output file.');
    const { appleClient } = await import('./streetroam-upload.mjs');
    const request = appleClient(process.env);
    if (process.argv[2] === 'internal') {
      const build = await internalBuildNumber(request);
      await appendFile(process.env.GITHUB_OUTPUT, 'build=' + build + '\n');
      console.log('Next available iOS build for internal testing: ' + build);
    } else {
      const { version, build } = await storePlan(request);
      await appendFile(process.env.GITHUB_OUTPUT, 'version=' + version + '\nbuild=' + build + '\n');
      console.log('App Store draft ' + version + ', next iOS build ' + build + '.');
    }
  } catch (error) {
    // The shared client only exposes the API status and sanitized Apple error codes.
    console.error(error instanceof TypeError ? 'Invalid Apple response or local configuration.' : error.message);
    process.exitCode = 1;
  }
}
