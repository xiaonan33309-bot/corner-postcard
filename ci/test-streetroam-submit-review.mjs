import assert from 'node:assert/strict';
import { test } from 'node:test';
import { submitForReview, whatsNew } from './streetroam-submit-review.mjs';

function fixture({ versionString = '1.2', audience = 'APP_STORE_ELIGIBLE', open = [], items = [] } = {}) {
  const changes = [];
  const request = async (method, path, { data, query } = {}) => {
    if (method !== 'GET') changes.push([method, path, data]);
    switch (method + ' ' + path) {
      case 'GET apps/6837998741/appStoreVersions':
        return { data: [
          { id: 'live', attributes: { versionString: '1.1', appVersionState: 'READY_FOR_DISTRIBUTION' } },
          { id: 'draft', attributes: { versionString, appVersionState: 'PREPARE_FOR_SUBMISSION' } }] };
      case 'GET builds':
        assert.equal(query['filter[version]'], '13');
        assert.equal(query['filter[preReleaseVersion.version]'], '1.2');
        return { data: [{ id: 'b13', attributes: { processingState: 'VALID', buildAudienceType: audience } }] };
      case 'PATCH appStoreVersions/draft/relationships/build':
        assert.deepEqual(data, { type: 'builds', id: 'b13' });
        return null;
      case 'GET appStoreVersions/draft/appStoreVersionLocalizations':
        return { data: [{ id: 'zh', attributes: { locale: 'zh-Hans' } }, { id: 'fr', attributes: { locale: 'fr-FR' } }, { id: 'nl', attributes: { locale: 'nl-NL' } }] };
      case 'PATCH appStoreVersionLocalizations/zh':
      case 'PATCH appStoreVersionLocalizations/fr':
      case 'PATCH appStoreVersionLocalizations/nl':
        return { data };
      case 'GET reviewSubmissions':
        return { data: open };
      case 'POST reviewSubmissions':
        return { data: { id: 'sub' } };
      case 'GET reviewSubmissions/sub/items':
        return { data: items };
      case 'POST reviewSubmissionItems':
        assert.equal(data.relationships.appStoreVersion.data.id, 'draft');
        return { data: { id: 'item' } };
      case 'PATCH reviewSubmissions/sub':
        assert.equal(data.attributes.submitted, true);
        return { data };
    }
    throw new Error('Unexpected ' + method + ' ' + path);
  };
  return { request, changes };
}

test('attaches the build, writes notes per locale and submits once', async () => {
  const { request, changes } = fixture();
  await submitForReview(request, '1.2', '13', () => {});
  assert.deepEqual(changes.map(([m, p]) => m + ' ' + p), [
    'PATCH appStoreVersions/draft/relationships/build',
    'PATCH appStoreVersionLocalizations/zh', 'PATCH appStoreVersionLocalizations/fr',
    'PATCH appStoreVersionLocalizations/nl', 'POST reviewSubmissions', 'POST reviewSubmissionItems', 'PATCH reviewSubmissions/sub']);
  assert.equal(changes[1][2].attributes.whatsNew, whatsNew['zh-Hans']);
  assert.equal(changes[2][2].attributes.whatsNew, whatsNew['fr-FR']);
  assert.equal(changes[3][2].attributes.whatsNew, whatsNew['en-US']);
});

test('reuses an open submission that already holds the version', async () => {
  const { request, changes } = fixture({ open: [{ id: 'sub' }],
    items: [{ relationships: { appStoreVersion: { data: { id: 'draft' } } } }] });
  await submitForReview(request, '1.2', '13', () => {});
  assert.ok(!changes.some(([m, p]) => p === 'reviewSubmissions' || p === 'reviewSubmissionItems'));
  assert.equal(changes.at(-1)[1], 'reviewSubmissions/sub');
});

test('refuses a wrong version or an internal-only build before changing anything', async () => {
  for (const options of [{ versionString: '1.3' }, { audience: 'INTERNAL_ONLY' }]) {
    const { request, changes } = fixture(options);
    await assert.rejects(submitForReview(request, '1.2', '13', () => {}));
    assert.deepEqual(changes, []);
  }
});

test('every release note fits the App Store limit', () => {
  for (const text of Object.values(whatsNew)) assert.ok(text.length > 20 && text.length < 4000);
});
