# Corner Map CloudKit schema

`schema.ckdb` is the public-database schema of container `iCloud.dev.streetroam.walk`.
It was imported into Development and deployed to Production on 2026-12-21.
A Production schema can only grow: fields and types cannot be removed or retyped.

To change it, edit this file, import it in CloudKit Console (Development > Import Schema), then use Deploy Schema Changes.

## Moderation (reports are reviewed within 24 hours)
- In CloudKit Console, open Production > Records, public database, and query `Report`, newest first. Each report names a `postcard` record name and a reason.
- To remove a postcard, delete it, or set its `hidden` to 1; the app only shows `hidden == 0`.
  Editing another user's record needs the `Moderator` security role: give it to your own iCloud user record once (Security Roles in the console).
- A postcard with 3 reports is already hidden on every phone (ReportRules.autoHideAt).
- To suspend a traveller, add their 8-character number (the `code` of their postcards, without `SC·` and dashes) to
  `banned` in `moderation.json` of the streetroam-support repository and push it to `main`. Within about an hour every
  phone hides their postcards and they can no longer put any up. Then delete their records here.
