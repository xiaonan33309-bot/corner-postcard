import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mock, test } from 'node:test';
import { deliver, readAppleSuccess, timing } from './streetroam-upload.mjs';

const groupName = 'StreetRoam 内测';
const ipa = Buffer.from('synthetic package');
const app = '6837998741';
const group = { type:'betaGroups', id:'group', attributes:{name:groupName, isInternalGroup:true} };
const build = { type:'builds', id:'signed-build', attributes:{version:'4', processingState:'VALID', buildAudienceType:'INTERNAL_ONLY'} };
const betaDetail = {type:'buildBetaDetails', attributes:{internalBuildState:'READY_FOR_BETA_TESTING'}};

function fixture({ existing, actualBuild = build.id, groups = [group], alreadyLinked = false, deny = false,
  audience = 'INTERNAL_ONLY', releaseVersion = '1.1', roster, unlinkedReads = 0 } = {}) {
  const changes = [];
  let committed = false, linked = alreadyLinked, confirmedLink = false;
  const request = async (method, path, {data,query} = {}) => {
    if (method !== 'GET') changes.push([method,path]);
    switch (method + ' ' + path) {
      case 'GET apps/' + app:
        return {data:{id:app, attributes:{bundleId:'dev.streetroam.walk'}}};
      case 'GET builds':
        assert.equal(query['filter[app]'], app);
        assert.equal(query['filter[version]'], existing === 'historical' ? '1' : '4');
        assert.equal(query['filter[preReleaseVersion.version]'], releaseVersion);
        return {data:committed || ['build','historical'].includes(existing) ? [{...build, attributes:{...build.attributes, version: query['filter[version]'], buildAudienceType:audience}}] : [], included:[betaDetail]};
      case 'GET apps/' + app + '/buildUploads':
        return {data:existing === 'upload' ? [{id:'earlier', attributes:{
          platform:'IOS', cfBundleShortVersionString:releaseVersion, cfBundleVersion:'4', state:{state:'AWAITING_UPLOAD'}}}] : []};
      case 'POST buildUploads':
        assert.equal(data.relationships.app.data.id, app);
        assert.equal(data.attributes.cfBundleShortVersionString, releaseVersion);
        return {data:{type:'buildUploads', id:'our-upload'}};
      case 'GET buildUploads/our-upload/buildUploadFiles':
        return {data:[]};
      case 'POST buildUploadFiles':
        assert.equal(data.relationships.buildUpload.data.id, 'our-upload');
        return {data:{id:'our-file'}};
      case 'GET buildUploadFiles/our-file':
        return {data:{attributes:{assetType:'ASSET', uti:'com.apple.ipa', fileName:'StreetRoam.ipa', fileSize:ipa.length,
          assetDeliveryState:{state:'AWAITING_UPLOAD'},
          uploadOperations:[{method:'PUT', offset:0, length:ipa.length, url:'https://storage.invalid/mock'}]}}};
      case 'PATCH buildUploadFiles/our-file':
        committed = true;
        return {data:{attributes:{assetDeliveryState:{state:'COMPLETE'}}}};
      case 'GET buildUploads/our-upload':
        if (unlinkedReads-- > 0) return {data:{id:'our-upload', relationships:{build:{data:null}}}};
        return {data:{id:'our-upload', relationships:{build:{data:{type:'builds', id:actualBuild}}}}};
      case 'GET apps/' + app + '/betaGroups':
        return {data:groups};
      case 'GET betaGroups/group/relationships/builds':
        if (linked) confirmedLink = true;
        return {data:linked ? [{type:'builds', id:build.id}] : []};
      case 'GET betaGroups/group/betaTesters':
        assert.ok(confirmedLink);
        assert.equal(query['fields[betaTesters]'], 'email');
        return roster(query.cursor);
      case 'POST betaGroups/group/relationships/builds':
        assert.deepEqual(data, [{type:'builds', id:build.id}]);
        if (deny) throw Error('mock 403');
        linked = true;
        return readAppleSuccess(new Response(null, {status:204}));
      default: throw Error('Unexpected request ' + method + ' ' + path);
    }
  };
  return {request, changes};
}

test('fresh internal uploads only assign the exact processed IPA to an existing internal group', async t => {
  const put = mock.method(globalThis, 'fetch', async (url, options) => {
    assert.equal(url, 'https://storage.invalid/mock');
    assert.equal(options.method, 'PUT');
    assert.deepEqual(options.body, ipa);
    return new Response(null, {status:200});
  });
  t.after(() => put.mock.restore());
  for (const existing of ['build','upload']) {
    const {request,changes} = fixture({existing});
    await assert.rejects(deliver(request,'4',ipa,false,groupName,'1.1'), /already exists/);
    assert.deepEqual(changes, []);
  }
  for (const alreadyLinked of [false,true]) {
    const {request,changes} = fixture({alreadyLinked});
    await deliver(request,'4',ipa,false,groupName,'1.1');
    assert.equal(changes.filter(([,path]) => path.endsWith('relationships/builds')).length, alreadyLinked ? 0 : 1);
  }
  for (const groups of [[],[group,group],[{...group,attributes:{name:groupName,isInternalGroup:false}}]]) {
    const {request,changes} = fixture({groups});
    await assert.rejects(deliver(request,'4',ipa,false,groupName,'1.1'), /does not uniquely identify/);
    assert.ok(!changes.some(([,path]) => path.endsWith('relationships/builds')));
  }
  // Apple may report the build ready before the upload record links to it.
  timing.poll = 0;
  const late = fixture({unlinkedReads:2});
  await deliver(late.request,'4',ipa,false,groupName,'1.1');
  assert.equal(late.changes.filter(([,path]) => path.endsWith('relationships/builds')).length, 1);
  const wrong = fixture({actualBuild:'another-build'});
  await assert.rejects(deliver(wrong.request,'4',ipa,false,groupName,'1.1'), /does not match/);
  assert.ok(!wrong.changes.some(([,path]) => path.endsWith('relationships/builds')));
  const denied = fixture({deny:true});
  await assert.rejects(deliver(denied.request,'4',ipa,false,groupName,'1.1'), /403/);
  const legacy = fixture({existing:'build', releaseVersion:'0.1.0'});
  await assert.rejects(deliver(legacy.request,'4',ipa,true,groupName,'1.1'), /recovery/);
  assert.deepEqual(legacy.changes, []);
  const recovery = fixture({existing:'historical', releaseVersion:'0.1.0'});
  await deliver(recovery.request, '1', ipa, true, undefined, '0.1.0');
  assert.deepEqual(recovery.changes, []);
});

test('optional tester check reads the assigned group and reports only verified membership', async t => {
  t.mock.method(globalThis, 'fetch', async () => new Response(null, {status:200}));
  const messages = [];
  t.mock.method(console, 'log', line => messages.push(line));
  const email = 'Synthetic.Member@EXAMPLE.invalid';
  const digest = createHash('sha256').update(email.toLowerCase()).digest('hex');
  const member = {type:'betaTesters', attributes:{email:'  ' + email + '  '}};
  const next = 'https://api.appstoreconnect.apple.com/v1/betaGroups/group/betaTesters?cursor=second';
  const cursors = [];
  const found = fixture({roster: cursor => {
    cursors.push(cursor);
    return cursor ? {data:[member]} : {data:[], links:{next}};
  }});
  await deliver(found.request, '4', ipa, false, groupName, '1.1', 'internal', digest.toUpperCase());
  assert.deepEqual(cursors, [undefined, 'second']);
  assert.match(messages.at(-1), /confirmed the requested tester is a member/);
  assert.ok(!messages.some(line => line.toLowerCase().includes(email.toLowerCase()) || line.includes(digest)));

  for (const roster of [
    () => ({data:[{type:'betaTesters', attributes:{email:'other@example.invalid'}}]}),
    () => ({data:[], links:{next}}), // A repeated cursor leaves the roster incomplete.
    () => ({data:[], links:{next:next.replace('/group/', '/another-group/')}}),
    () => { throw Error('Permission denied for ' + email); },
  ]) {
    const run = fixture({alreadyLinked:true, roster});
    await assert.rejects(deliver(run.request, '4', ipa, false, groupName, '1.1', 'internal', digest),
      {message:'Build distributed to the internal group; requested tester membership unconfirmed.'});
  }
  const invalid = fixture();
  await assert.rejects(deliver(invalid.request, '4', ipa, false, groupName, '1.1', 'internal', 'invalid'), /Invalid tester/);
  assert.deepEqual(invalid.changes, []);
});

test('an App Store candidate must be new, linked to this delivery and eligible for release', async t => {
  t.mock.method(globalThis, 'fetch', async () => new Response(null, {status:200}));
  const releaseVersion = '1.0';
  const options = {releaseVersion, audience:'APP_STORE_ELIGIBLE'};
  const accept = fixture(options);
  await deliver(accept.request, '4', ipa, false, undefined, releaseVersion, 'app-store');
  assert.deepEqual(accept.changes.map(([method, path]) => [method,path]), [
    ['POST','buildUploads'], ['POST','buildUploadFiles'], ['PATCH','buildUploadFiles/our-file'],
  ]);
  for (const existing of ['build','upload']) {
    const taken = fixture({...options, existing});
    await assert.rejects(deliver(taken.request, '4', ipa, false, undefined, releaseVersion, 'app-store'), /already exists/);
    assert.deepEqual(taken.changes, []);
  }
  const restricted = fixture({releaseVersion});
  await assert.rejects(deliver(restricted.request, '4', ipa, false, undefined, releaseVersion, 'app-store'), /App Store eligible/);
  const wrong = fixture({...options, actualBuild:'another-build'});
  await assert.rejects(deliver(wrong.request, '4', ipa, false, undefined, releaseVersion, 'app-store'), /does not match/);
});
