// Feedback relay for the Alpha apps (AlphaDCP, AlphaSUB).
//
// The in-app "Send" button posts a report here; this Worker files it as a
// public issue in the app's own GitHub repository, through a GitHub App.
// Nothing else is involved: no server to keep alive, no mailbox, no
// person's account that GitHub's anti-spam could suspend for filing many
// issues in a row — when that happens, every issue the account wrote is
// hidden until the suspension is lifted.
//
// The apps are open source and anyone may report, so every report is public.
// Before it is published, absolute file paths are removed (a path names the
// reporter's volumes and folders, and a film's working title often sits in
// one), and so are e-mail addresses.
//
// Secrets, set with `wrangler secret put`, never in this file:
//   GITHUB_APP_ID           the App's numeric id
//   GITHUB_APP_PRIVATE_KEY  its private key, PKCS#8 PEM (see README.md)
// Binding (wrangler.toml): FEEDBACK_LIMITER, a rate limit per address.

import { LIMITS, fileIssue, json, normalise } from "./lib.js";

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname !== "/api/feedback") return json({ error: "not found" }, 404);
    if (request.method !== "POST") return json({ error: "method not allowed" }, 405);

    if (env.FEEDBACK_LIMITER) {
      const ip = request.headers.get("CF-Connecting-IP") || "unknown";
      const { success } = await env.FEEDBACK_LIMITER.limit({ key: ip });
      if (!success) return json({ error: "too many reports, try again later" }, 429);
    }

    const raw = await request.text();
    if (raw.length > LIMITS.body) return json({ error: "report too large" }, 413);
    let body;
    try { body = JSON.parse(raw); } catch { return json({ error: "invalid JSON" }, 400); }

    const report = normalise(body);
    if (!report) return json({ error: "empty report" }, 422);

    try {
      const issue = await fileIssue(report, env);
      return json({ ok: true, url: issue.html_url, number: issue.number });
    } catch (error) {
      console.error("filing failed:", error && error.message);
      return json({ error: "the report could not be filed" }, 502);
    }
  },
};
