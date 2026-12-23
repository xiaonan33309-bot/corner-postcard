// Fetch the App Store provisioning profile named by PROFILE_UUID from App Store Connect.
// The sign script still verifies the profile (Apple signature, UUID, team, certificate,
// entitlements), so this only spares a secret update each time Apple regenerates it,
// for example after a capability such as iCloud is added to the App ID.
import { writeFile } from 'node:fs/promises';
import { appleClient } from './streetroam-upload.mjs';

const uuid = (process.env.PROFILE_UUID || '').toLowerCase();
const out = process.argv[2];
if (!/^[a-f0-9-]{36}$/.test(uuid) || !out) throw new Error('PROFILE_UUID and an output path are required.');

const request = appleClient(process.env);
const result = await request('GET', 'profiles', { query: {
  'filter[profileType]': 'IOS_APP_STORE',
  'fields[profiles]': 'uuid,profileState,profileContent',
  limit: '200',
} });
const match = (result.data || []).filter(item => (item.attributes.uuid || '').toLowerCase() === uuid);
if (match.length !== 1 || match[0].attributes.profileState !== 'ACTIVE' || !match[0].attributes.profileContent) {
  console.error('App Store Connect has no single active App Store profile with the configured UUID.');
  process.exit(1);
}
await writeFile(out, Buffer.from(match[0].attributes.profileContent, 'base64'), { mode: 0o600 });
console.log('Fetched the App Store profile ' + uuid + ' from App Store Connect.');
