import assert from 'node:assert/strict';
import { test } from 'node:test';
import { internalBuildNumber, storePlan } from './streetroam-store-plan.mjs';

const app = 'apps/6837998741';
const versions = app + '/appStoreVersions';
const uploads = app + '/buildUploads';
const draft = {type: 'appStoreVersions', id: 'draft', attributes: {
  platform: 'IOS', appVersionState: 'PREPARE_FOR_SUBMISSION', versionString: '1.0',
}};
const resource = (type, attributes) => ({type, id: 'fixture', attributes});

function fixture(overrides = {}) {
  const pages = {
    [app]: {data: resource('apps', {bundleId: 'dev.streetroam.walk'})},
    [versions]: {data: [draft]},
    builds: {data: [resource('builds', {version: '4'})]},
    [uploads]: {data: [resource('buildUploads', {platform: 'IOS', cfBundleVersion: '5'})]},
  };
  pages[app].data.id = '6837998741';
  Object.assign(pages, overrides);
  return async (method, path, {query}) => {
    assert.equal(method, 'GET');
    if (path === 'builds') {
      assert.equal(query['filter[app]'], '6837998741');
      assert.equal(query['filter[preReleaseVersion.platform]'], 'IOS');
    }
    if (path === uploads || path === versions) assert.equal(query['filter[platform]'], 'IOS');
    const result = pages[path + (query.cursor ? '?' + query.cursor : '')];
    assert.ok(result, 'unexpected request ' + path);
    return result;
  };
}

test('uses the existing editable draft and the highest occupied Apple build or upload', async () => {
  assert.deepEqual(await storePlan(fixture()), {version: '1.0', build: '6'});
  const next = 'https://api.appstoreconnect.apple.com/v1/' + uploads + '?cursor=page2';
  const request = fixture({
    [versions]: {data: [
      {...draft, attributes: {...draft.attributes, appVersionState: 'READY_FOR_DISTRIBUTION'}},
      {...draft, attributes: {platform: 'IOS', appStoreState: 'REJECTED', versionString: '1.2.3'}},
    ]},
    builds: {data: [resource('builds', {version: '8'})]},
    [uploads]: {data: [], links: {next}},
    [uploads + '?page2']: {data: [resource('buildUploads', {platform: 'IOS', cfBundleVersion: '10'})]},
  });
  assert.deepEqual(await storePlan(request), {version: '1.2.3', build: '11'});
});

test('internal allocation includes reserved uploads and does not require a store draft', async () => {
  const request = fixture({
    [versions]: undefined,
    builds: {data: [resource('builds', {version: '6'})]},
    [uploads]: {data: [resource('buildUploads', {platform: 'IOS', cfBundleVersion: '7'})]},
  });
  assert.equal(await internalBuildNumber(request), '8');
  await assert.rejects(internalBuildNumber(fixture({[app]: {data: resource('apps', {bundleId: 'other'})}})), /expected StreetRoam/);
});

test('fails closed on wrong app, ambiguous version, unsafe output, or unsupported build number', async () => {
  await assert.rejects(storePlan(fixture({[app]: {data: resource('apps', {bundleId: 'other'})}})), /expected StreetRoam/);
  for (const list of [[], [draft, draft]]) {
    await assert.rejects(storePlan(fixture({[versions]: {data: list}})), /exactly one/);
  }
  const bad = {...draft.attributes, versionString: '1.0\nbuild=5'};
  await assert.rejects(storePlan(fixture({[versions]: {data: [resource('appStoreVersions', bad)]}})), /numeric marketing/);
  for (const version of ['1.1', '5\n', '10000', '9999']) {
    await assert.rejects(storePlan(fixture({builds: {data: [resource('builds', {version})]}})), /signing/);
  }
});

test('does not follow an incomplete, cross-endpoint or cyclic Apple inventory', async () => {
  for (const next of ['https://example.invalid/v1/builds?cursor=c', 'https://api.appstoreconnect.apple.com/v1/apps?cursor=c']) {
    await assert.rejects(storePlan(fixture({builds: {data: [], links: {next}}})), /pagination/);
  }
  const page = {data: [], links: {next: 'https://api.appstoreconnect.apple.com/v1/builds?cursor=repeat'}};
  await assert.rejects(storePlan(fixture({builds: page, 'builds?repeat': page})), /pagination/);
  await assert.rejects(storePlan(fixture({builds: {}})), /incomplete/);
  await assert.rejects(storePlan(fixture({[uploads]: {data: [
    resource('buildUploads', {platform: 'TV_OS', cfBundleVersion: '15'}),
  ]}})), /different platform/);
});
