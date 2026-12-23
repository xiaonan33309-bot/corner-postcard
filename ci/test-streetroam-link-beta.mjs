import assert from 'node:assert/strict';
import { test } from 'node:test';
import { finish } from './streetroam-link-beta.mjs';

/** App Store Connect with one upload that is ready after `wait` looks. */
function apple(wait, uploads = [{ attributes: { platform: 'IOS', cfBundleShortVersionString: '2.7', cfBundleVersion: '35', state: { state: 'PROCESSING' } } }]) {
  const posts = [];
  let looks = 0;
  const request = async (method, path, { data } = {}) => {
    if (method === 'POST') { posts.push([path, data]); return undefined; }
    if (path === 'builds') {
      return ++looks <= wait ? { data: [] } : {
        data: [{ id: 'b', attributes: { version: '35', processingState: 'VALID', buildAudienceType: 'INTERNAL_ONLY' } }],
        included: [{ type: 'buildBetaDetails', attributes: { internalBuildState: 'READY_FOR_BETA_TESTING' } }] };
    }
    if (path.endsWith('/buildUploads')) return { data: uploads };
    if (path.endsWith('/betaGroups')) return { data: [{ type: 'betaGroups', id: 'g', attributes: { name: '内测', isInternalGroup: true } }] };
    return { data: posts.length ? [{ type: 'builds', id: 'b' }] : [] };
  };
  return { request, posts };
}

test('waits for Apple, then puts the build in the group once', async () => {
  const { request, posts } = apple(2);
  await finish(request, '2.7', '35', '内测', async () => {});
  assert.deepEqual(posts, [['betaGroups/g/relationships/builds', [{ type: 'builds', id: 'b' }]]]);
});

test('says so when there is no such upload, or Apple never finishes', async () => {
  await assert.rejects(finish(apple(9, []).request, '2.7', '35', '内测', async () => {}), /never delivered/);
  await assert.rejects(finish(apple(9).request, '2.7', '35', '内测', async () => {}, 3), /still processing/);
});
