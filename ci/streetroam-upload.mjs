import { createHash, createPrivateKey, sign } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';

const app = '6837998741';
const bundle = 'dev.streetroam.walk';
const api = 'https://api.appstoreconnect.apple.com/v1/';
const fileFields = 'assetType,fileName,fileSize,uti,sourceFileChecksums,assetDeliveryState,uploadOperations';
const hash = (algorithm, bytes) => createHash(algorithm).update(bytes).digest();
const stateOf = item => item.attributes.state.state;
// Wait between Apple processing polls; tests shorten it.
export const timing = { poll: 30_000 };

class DeliveryError extends Error {}
function requireValue(ok, message) {
  if (!ok) throw new DeliveryError(message);
}
function codes(errors) {
  return (errors || []).map(error => error.code).filter(code => /^[A-Z0-9_.-]{1,100}$/.test(code)).slice(0,4).join(', ');
}
class AppleError extends DeliveryError {
  constructor(method, status, errors) {
    super(`Apple API ${method} HTTP ${status} ${codes(errors)}`.trim());
    this.status = status;
  }
}

export function readAppleSuccess(response) {
  return response.status === 204 ? undefined : response.json();
}

export function appleClient(env) {
  requireValue(/^[A-Z0-9]{10}$/.test(env.KEY_ID) && env.ISSUER && env.UPLOAD_KEY, 'Apple credentials are incomplete.');
  let key;
  try { key = createPrivateKey(env.UPLOAD_KEY); }
  catch { throw new DeliveryError('Apple upload key could not be parsed.'); }
  requireValue(key.asymmetricKeyDetails?.namedCurve === 'prime256v1', 'Expected an Apple ES256 upload key.');
  const encoded = object => Buffer.from(JSON.stringify(object)).toString('base64url');
  let jwt, expires = 0;
  return async (method, path, { query = {}, data } = {}) => {
    const url = new URL(api + path);
    for (const [name, value] of Object.entries(query)) url.searchParams.set(name, value);
    for (let attempt = 0; ; attempt++) {
      const now = Math.floor(Date.now() / 1000);
      if (now + 30 >= expires) {
        expires = now + 300;
        const header = encoded({ alg: 'ES256', kid: env.KEY_ID, typ: 'JWT' });
        const claims = encoded({ iss: env.ISSUER, iat: now, exp: expires, aud: 'appstoreconnect-v1' });
        const message = header + '.' + claims;
        jwt = message + '.' + sign('sha256', Buffer.from(message), { key, dsaEncoding: 'ieee-p1363' }).toString('base64url');
      }
      const headers = { Authorization: 'Bearer ' + jwt };
      if (data) headers['Content-Type'] = 'application/json';
      let response;
      try {
        response = await fetch(url, { method, headers, body: data && JSON.stringify({data}),
          redirect: 'error', signal: AbortSignal.timeout(45_000) });
      } catch {
        if (method === 'GET' && attempt < 2) { await sleep(2000 * (attempt + 1)); continue; }
        throw new AppleError(method, 0, []);
      }
      if (response.ok) return readAppleSuccess(response);
      const payload = await response.json().catch(() => ({}));
      if (method === 'GET' && (response.status === 429 || response.status >= 500) && attempt < 3) {
        await sleep(Math.min(60, Number(response.headers.get('retry-after')) || 2 ** (attempt + 1)) * 1000);
        continue;
      }
      throw new AppleError(method, response.status, payload.errors);
    }
  };
}

function rows(result) {
  requireValue(Array.isArray(result.data) && !result.links?.next, 'Apple returned an incomplete match list.');
  return result.data;
}

export async function inspect(request, build, marketingVersion, store) {
  const result = await request('GET', 'builds', {query: {
    'filter[app]': app, 'filter[version]': build, 'filter[preReleaseVersion.version]': marketingVersion,
    'filter[preReleaseVersion.platform]': 'IOS', include: 'buildBetaDetail,betaGroups' }});
  const builds = rows(result);
  requireValue(builds.length <= 1, 'Multiple App Store Connect builds matched.');
  if (builds.length) {
    const attrs = builds[0].attributes;
    const linked = result.included || [];
    const internal = linked.find(row => row.type === 'buildBetaDetails')?.attributes.internalBuildState;
    const groups = linked.filter(row => row.type === 'betaGroups' && row.attributes.isInternalGroup).length;
    const state = attrs.processingState;
    console.log(`Apple build ${marketingVersion} (${build}): processing=${state} audience=${attrs.buildAudienceType} internal=${internal || 'pending'} linkedInternalGroups=${groups}`);
    requireValue(!attrs.expired && !['FAILED','INVALID'].includes(state), 'Apple rejected or expired the build.');
    if (state === 'VALID') {
      requireValue(attrs.version === build, 'Apple returned a different build number.');
      if (store) {
        requireValue(attrs.buildAudienceType === 'APP_STORE_ELIGIBLE',
          'Apple could not confirm the requested App Store eligible build.');
        return { kind: 'ready', buildId: builds[0].id };
      }
      requireValue(attrs.buildAudienceType === 'INTERNAL_ONLY', 'Apple could not confirm internal-only distribution.');
      if (['READY_FOR_BETA_TESTING','IN_BETA_TESTING'].includes(internal)) return { kind: 'ready', buildId: builds[0].id };
      requireValue(!['MISSING_EXPORT_COMPLIANCE','PROCESSING_EXCEPTION','EXPIRED','IN_EXPORT_COMPLIANCE_REVIEW'].includes(internal),
        `TestFlight requires attention: ${internal}`);
    }
    return { kind: 'processing' };
  }
  const uploads = rows(await request('GET', `apps/${app}/buildUploads`, {query: {
    'filter[cfBundleShortVersionString]': marketingVersion, 'filter[cfBundleVersion]': build, 'filter[platform]': 'IOS' }}));
  requireValue(uploads.every(row => row.attributes.platform === 'IOS' &&
    row.attributes.cfBundleShortVersionString === marketingVersion && row.attributes.cfBundleVersion === build),
    'Apple returned an upload outside the requested build.');
  if (!uploads.length) return { kind: 'absent' };
  const states = uploads.map(stateOf);
  console.log('Apple build upload: ' + states.join(', '));
  if (states.some(s => ['PROCESSING','COMPLETE'].includes(s))) return { kind: 'processing' };
  const waiting = uploads.filter(row => stateOf(row) === 'AWAITING_UPLOAD');
  requireValue(waiting.length === 1 && uploads.every(row => ['AWAITING_UPLOAD','FAILED'].includes(stateOf(row))),
    'No unique pending upload to resume. ' + uploads.map(row => codes(row.attributes.state.errors)).filter(Boolean).join(', '));
  return { kind: 'waiting', id: waiting[0].id };
}

// A lost POST response may still have created a record. Read it back before doing more work.
async function reserve(request, path, data, readAfterConflict) {
  try { return (await request('POST', path, {data})).data; }
  catch (error) {
    if (!(error instanceof AppleError) || (error.status !== 0 && error.status !== 409 && error.status < 500)) throw error;
    const existing = await readAfterConflict();
    if (!existing) throw error;
    return existing;
  }
}

function fileReservation(request, uploadId) {
  return request('GET', `buildUploads/${encodeURIComponent(uploadId)}/buildUploadFiles`, {
    query: {'fields[buildUploadFiles]': fileFields}
  }).then(result => {
    const matches = rows(result).filter(item => item.attributes.assetType === 'ASSET');
    requireValue(matches.length <= 1, 'Apple returned multiple primary build files.');
    return matches[0];
  });
}

export function ranges(operations, size) {
  const ordered = [...(operations || [])].sort((a,b) => a.offset - b.offset);
  let offset = 0;
  for (const op of ordered) {
    requireValue(op.method === 'PUT' && op.offset === offset && Number.isSafeInteger(op.length) &&
      op.length > 0 && offset + op.length <= size, 'Apple returned an incomplete or overlapping byte range.');
    requireValue(URL.canParse(op.url) && new URL(op.url).protocol === 'https:', 'Apple returned an invalid storage destination.');
    offset += op.length;
  }
  requireValue(offset === size, 'Apple did not provide upload operations covering the entire IPA.');
  return ordered;
}

async function putPart(op, bytes) {
  const headers = new Headers((op.requestHeaders || []).map(({ name, value }) => [name,value]));
  // This separate request contains only the headers Apple supplied for its storage endpoint.
  let response;
  try {
    response = await fetch(op.url, {method:'PUT', headers, body:bytes, redirect:'error', signal:AbortSignal.timeout(120_000)});
  } catch { throw new DeliveryError('Apple storage PUT did not return a receipt.'); }
  requireValue(response.ok, `Apple storage PUT returned HTTP ${response.status}.`);
  await response.body?.cancel();
}

export async function deliverFile(request, uploadId, ipa, put = putPart, newUpload = false) {
  const attributes = {assetType:'ASSET', fileName:'StreetRoam.ipa', fileSize:ipa.length, uti:'com.apple.ipa'};
  const look = () => fileReservation(request, uploadId);
  let file = await look();
  requireValue(!newUpload || !file, 'A file already exists in the newly created upload.');
  if (!file) {
    file = await reserve(request, 'buildUploadFiles', {type:'buildUploadFiles', attributes,
      relationships:{buildUpload:{data:{type:'buildUploads',id:uploadId}}}}, look);
  }
  const path = 'buildUploadFiles/' + encodeURIComponent(file.id);
  const readBack = async () => (await request('GET', path, {query:{'fields[buildUploadFiles]':fileFields}})).data.attributes;
  const attrs = await readBack();
  requireValue(attrs.assetType === 'ASSET' && attrs.uti === attributes.uti && attrs.fileSize === ipa.length,
    'The reserved Apple file does not match the IPA type or size.');
  const existing = attrs.sourceFileChecksums?.file;
  if (existing) {
    const algorithm = {SHA_256:'sha256', MD5:'md5'}[existing.algorithm];
    requireValue(algorithm && typeof existing.hash === 'string', 'Apple returned an unsupported source checksum.');
    const digest = hash(algorithm, ipa);
    requireValue(digest.toString('hex') === existing.hash.toLowerCase() || digest.toString('base64') === existing.hash,
      'The reserved Apple file has a different source checksum.');
  } else {
    requireValue(attrs.fileName === attributes.fileName, 'The reserved Apple file has an unverified name.');
  }
  const state = attrs.assetDeliveryState?.state;
  console.log(`Apple IPA file: ${state}`);
  if (['UPLOAD_COMPLETE','COMPLETE'].includes(state)) return;
  requireValue(state === 'AWAITING_UPLOAD', 'Apple file cannot accept bytes. ' + codes(attrs.assetDeliveryState?.errors));
  const operations = ranges(attrs.uploadOperations, ipa.length);
  for (const op of operations) await put(op, ipa.subarray(op.offset, op.offset + op.length));
  console.log(`Apple storage accepted ${ipa.length} IPA bytes in ${operations.length} part(s).`);
  let receipt;
  try {
    receipt = (await request('PATCH', path, {data:{type:'buildUploadFiles', id:file.id, attributes:{uploaded:true}}})).data.attributes;
  } catch (error) {
    const observed = await readBack();
    if (!['UPLOAD_COMPLETE','COMPLETE'].includes(observed.assetDeliveryState?.state)) throw error;
    receipt = observed;
  }
  console.log('Apple file commit: ' + (receipt.assetDeliveryState?.state || 'accepted'));
  requireValue(receipt.assetDeliveryState?.state !== 'FAILED', 'Apple rejected the committed file. ' + codes(receipt.assetDeliveryState?.errors));
}

async function confirmGroupTester(request, groupId, expectedDigest) {
  const path = 'betaGroups/' + encodeURIComponent(groupId) + '/betaTesters';
  const endpoint = new URL(path, api);
  const cursors = new Set();
  const query = {'fields[betaTesters]':'email', limit:200};
  // Roster responses stay in memory. Every failure reports only the delivery and membership states.
  try {
    while (true) {
      const page = await request('GET', path, {query});
      if (!Array.isArray(page?.data)) break;
      const matches = page.data.some(member => {
        const email = member?.attributes?.email;
        return member?.type === 'betaTesters' && typeof email === 'string' && email.trim() &&
          hash('sha256', email.trim().toLowerCase()).toString('hex') === expectedDigest.toLowerCase();
      });
      if (matches) {
        console.log('Apple confirmed the requested tester is a member of the distributed internal group.');
        return;
      }
      if (!page.links?.next) break;
      const next = new URL(page.links.next, endpoint);
      const cursor = next.searchParams.get('cursor');
      if (next.origin !== endpoint.origin || next.pathname !== endpoint.pathname || !cursor || cursors.has(cursor)) break;
      cursors.add(cursor);
      query.cursor = cursor;
    }
  } catch {
    // This includes denied access, malformed pagination and transport failures.
  }
  throw new DeliveryError('Build distributed to the internal group; requested tester membership unconfirmed.');
}

export async function assignInternalGroup(request, buildId, groupName, testerDigest) {
  const groups = rows(await request('GET', `apps/${app}/betaGroups`, {query: {
    'fields[betaGroups]':'name,isInternalGroup', limit:200 }}));
  const matches = groups.filter(row => row.type === 'betaGroups' && row.attributes.name === groupName);
  requireValue(matches.length === 1 && matches[0].attributes.isInternalGroup === true && matches[0].id,
    'The requested group does not uniquely identify an existing internal group for this app.');
  const path = 'betaGroups/' + encodeURIComponent(matches[0].id) + '/relationships/builds';
  const linked = async () => rows(await request('GET', path, {query:{limit:200}}))
    .some(row => row.type === 'builds' && row.id === buildId);
  if (!await linked()) {
    let uncertainPost;
    try { await request('POST', path, {data:[{type:'builds', id:buildId}]}); }
    catch (error) {
      // A concurrent automatic assignment or lost response can leave the relationship in place.
      if (!(error instanceof AppleError) || ![0,409,500,502,503,504].includes(error.status)) throw error;
      uncertainPost = error;
    }
    for (let attempt = 0; !await linked(); attempt++) {
      if (attempt === 3) throw uncertainPost || new DeliveryError('Apple has not confirmed this build in the requested internal group.');
      await sleep(2000);
    }
  }
  console.log('Apple confirmed access for the requested internal TestFlight group.');
  if (testerDigest) await confirmGroupTester(request, matches[0].id, testerDigest);
}

export async function deliver(request, build, ipa, resumeOnly, groupName, releaseVersion, mode = 'internal', testerDigest) {
  const store = mode === 'app-store';
  requireValue((store || mode === 'internal') && typeof releaseVersion === 'string' &&
    /^\d+(?:\.\d+){0,2}$/.test(releaseVersion), 'Invalid release version or mode.');
  requireValue(!store || (!resumeOnly && !groupName), 'Invalid App Store release parameters.');
  requireValue(!resumeOnly || (!store && !groupName && build === '1' && releaseVersion === '0.1.0'),
    'Historical recovery is restricted to the original internal 0.1.0 (1) artifact.');
  requireValue(!testerDigest || (!store && !resumeOnly && groupName && /^[a-f0-9]{64}$/i.test(testerDigest)),
    'Invalid tester verification input for this delivery.');
  const info = await request('GET', `apps/${app}`, {query:{'fields[apps]':'bundleId'}});
  requireValue(info.data.id === app && info.data.attributes.bundleId === bundle, 'Unexpected App Store Connect app.');
  const inspectBuild = () => inspect(request, build, releaseVersion, store);
  let match = await inspectBuild();
  const freshUpload = store || (!resumeOnly && Boolean(groupName));
  if (freshUpload) requireValue(match.kind === 'absent', 'This build number already exists in Apple uploads or builds.');
  let createdUploadId;
  if (match.kind === 'ready') return;
  if (match.kind === 'absent') {
    requireValue(!resumeOnly, 'The existing upload reservation was not found. No new one was created.');
    const findMatch = async () => {
      match = await inspectBuild();
      return match.kind === 'waiting' ? {id:match.id} : (match.kind === 'absent' ? null : {});
    };
    const data = {type:'buildUploads',
      attributes:{cfBundleShortVersionString:releaseVersion,cfBundleVersion:build,platform:'IOS'},
      relationships:{app:{data:{type:'apps',id:app}}}};
    // Only a successful creation response establishes ownership of a new upload.
    const row = freshUpload ? (await request('POST', 'buildUploads', {data})).data :
      await reserve(request, 'buildUploads', data, findMatch);
    if (freshUpload) {
      requireValue(row?.type === 'buildUploads' && row.id, 'Apple did not confirm a new build upload.');
      createdUploadId = row.id;
    }
    if (row.id) match = {kind:'waiting',id:row.id};
  }
  if (match.kind === 'waiting') await deliverFile(request, match.id, ipa, putPart, freshUpload);
  for (let poll = 0; poll < 70; poll++) {
    const observed = await inspectBuild();
    if (observed.kind === 'ready') {
      if (freshUpload) {
        const upload = (await request('GET', 'buildUploads/' + encodeURIComponent(createdUploadId), {query:{
          include:'build', 'fields[buildUploads]':'build', 'fields[builds]':'version' }})).data;
        const linkedBuild = upload?.relationships?.build?.data;
        requireValue(upload?.id === createdUploadId && observed.buildId, 'The ready build does not match this run’s upload.');
        // Apple can report the build ready before it links the upload record to it: wait for the link.
        if (!linkedBuild) {
          console.log('Apple has not linked this upload to its build yet.');
          await sleep(timing.poll);
          continue;
        }
        requireValue(linkedBuild.type === 'builds' && linkedBuild.id === observed.buildId,
          'The ready build does not match this run’s upload.');
        if (!store) await assignInternalGroup(request, observed.buildId, groupName, testerDigest);
        else console.log(`Apple verified the App Store candidate ${releaseVersion} (${build}): APP_STORE_ELIGIBLE.`);
      }
      return;
    }
    await sleep(30_000);
  }
  throw new DeliveryError('Apple has not reached a final processing state. Check the existing upload in App Store Connect.');
}

async function main() {
  const { BUILD:build, EXPECTED:expected, RESUME_ONLY:resume } = process.env;
  const mode = process.argv[3];
  requireValue(mode === undefined || mode === 'app-store', 'Invalid upload mode.');
  const releaseVersion = process.env.RELEASE_VERSION;
  requireValue(/^[1-9][0-9]{0,3}$/.test(build) && (resume !== 'true' || build === '1'), 'Invalid build for this dispatch.');
  const ipa = await readFile(process.argv[2]);
  requireValue(hash('sha256',ipa).toString('hex') === expected, 'Signed IPA SHA-256 mismatch.');
  console.log(`Verified the signed StreetRoam ${releaseVersion} (${build}) IPA.`);
  await deliver(appleClient(process.env), build, ipa, resume === 'true', process.env.INTERNAL_BETA_GROUP,
    releaseVersion, mode, process.env.VERIFY_TESTER_SHA256);
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  main().catch(error => {
    console.error(error instanceof DeliveryError ? error.message : 'Unexpected delivery response or local input error.');
    process.exitCode = 1;
  });
}
