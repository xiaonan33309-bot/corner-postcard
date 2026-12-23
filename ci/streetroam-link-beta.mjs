// Finishes a TestFlight delivery whose workflow ended while Apple was still processing the build: waits until the
// build is ready and puts it in the internal group. Uploads nothing.
//   node ci/streetroam-link-beta.mjs          (env RELEASE_VERSION, BUILD, INTERNAL_BETA_GROUP)
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { appleClient, assignInternalGroup, inspect } from './streetroam-upload.mjs';

export async function finish(request, version, build, group, pause = () => new Promise(done => setTimeout(done, 60_000)), tries = 170) {
  for (let i = 0; i < tries; i++) {
    const found = await inspect(request, build, version, false);
    if (found.kind === 'ready') return assignInternalGroup(request, found.buildId, group);
    if (found.kind !== 'processing') throw new Error(`Build ${version} (${build}) was never delivered to Apple.`);
    await pause();
  }
  throw new Error('Apple is still processing the build.');
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  const { RELEASE_VERSION: version = '', BUILD: build = '', INTERNAL_BETA_GROUP: group } = process.env;
  if (!/^\d+(?:\.\d+){0,2}$/.test(version) || !/^[1-9]\d{0,3}$/.test(build) || !group) throw new Error('Invalid version or build.');
  await finish(appleClient(process.env), version, build, group);
}
