# Feedback relay

The in-app **Send** button of AlphaDCP and AlphaSUB (`FeedbackClient` in
`Sources/AlphaSub/UI/BugReport.swift`) posts here:

    POST https://feedback.cobaltfilms.be/api/feedback
    {"kind": "bug"|"feature", "summary": "…", "details": "…",
     "app_version": "1.6.13", "product": "alphadcp"|"alphasub"|"alphareplica"}

The Worker files the report as a **public issue** in the app's own repository
(`cobaltfilms/AlphaDCP`, `cobaltfilms/AlphaSub` or `cobaltfilms/AlphaReplica`;
an unknown product goes to AlphaSub), labelled `from-app` and
`bug` or `enhancement`, and answers `{"ok": true, "url": …, "number": …}`; the
app opens that URL so the reporter can follow the issue.

- **Who files it:** a GitHub App, never a person's account. An account that
  opens many issues in a row can be flagged by GitHub's anti-spam, and every
  issue it wrote is then hidden until the flag is lifted.
- **What is removed before publishing:** absolute file paths (a path keeps
  only its extension, `[path].mxf`) and e-mail addresses. The reporter is
  anonymous; the issue says so.
- **Limits:** 5 reports a minute per address (Cloudflare rate limit), 200
  characters of summary, 8000 of details, 32 KB per request.
- **Nothing secret is in this folder.** The App's id and key are Worker
  secrets.

## Tests

    node --test Services/feedback-worker/test.mjs

They run the Worker against a stand-in GitHub, with a key generated on the
spot: no network, no real App.

## Setting it up (once)

1. **Create the GitHub App** — `cobaltfilms` is a user account, so:
   github.com/settings/apps/new, signed in as `cobaltfilms`.
   - Name: e.g. `Alpha Feedback` (names are unique on GitHub); homepage:
     https://github.com/cobaltfilms.
   - Webhook: **off** (untick Active).
   - Repository permissions: **Issues: Read and write** (Metadata: Read-only
     comes with it). Nothing else.
   - Where can it be installed: *Only on this account*.
2. **Install it** on the `cobaltfilms` account, *Only select repositories*:
   `AlphaDCP`, `AlphaSub` and `AlphaReplica`. A new app needs its repository
   added to the installation AND to `REPOSITORIES` in `lib.js`.
3. **Generate a private key** (App page ▸ Private keys) and convert it to
   PKCS#8, the form the Worker's WebCrypto reads:

       openssl pkcs8 -topk8 -nocrypt -in alpha-feedback.*.private-key.pem -out key-pkcs8.pem

4. **Deploy** from this folder (`npx wrangler login` once):

       npx wrangler secret put GITHUB_APP_ID            # the App ID on the App's page
       npx wrangler secret put GITHUB_APP_PRIVATE_KEY < key-pkcs8.pem
       npx wrangler deploy

   `wrangler.toml` names the Worker `alpha-feedback` and attaches the custom
   domain `feedback.cobaltfilms.be` (zone `cobaltfilms.be`); Cloudflare makes
   the DNS record and certificate. Delete both key files afterwards: GitHub
   can issue a new one at any time.
5. **Labels** `from-app`, `bug` and `enhancement` should exist in both
   repositories. If one is missing the issue is filed without labels rather
   than lost.
6. **Check** (this files a real issue — close it afterwards):

       curl -sS -X POST https://feedback.cobaltfilms.be/api/feedback \
         -H 'Content-Type: application/json' \
         -d '{"kind":"bug","summary":"Relay check","details":"Test, please close.","product":"alphadcp"}'

   expect `{"ok":true,"url":"https://github.com/cobaltfilms/AlphaDCP/issues/…"}`.

## Builds already installed

Builds up to AlphaDCP 1.6.13 post to `https://license.alpha-sub.com/api/feedback`.
To keep them working while that name still exists, add a second route to the
same Worker — `license.alpha-sub.com/api/feedback` on the `alpha-sub.com`
zone. It only answers that path; anything else under `license.` is untouched.
