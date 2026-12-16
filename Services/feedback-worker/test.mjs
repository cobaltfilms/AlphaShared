// node --test Services/feedback-worker/test.mjs
//
// Runs the Worker against a stand-in GitHub: no network, no real App.
import { test } from "node:test";
import assert from "node:assert/strict";
import { generateKeyPairSync, createVerify } from "node:crypto";
import worker from "./worker.js";
import { appJWT, issueFor, normalise, redact } from "./lib.js";

const { privateKey, publicKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
const pkcs8 = privateKey.export({ type: "pkcs8", format: "pem" });
const env = { GITHUB_APP_ID: "12345", GITHUB_APP_PRIVATE_KEY: pkcs8 };

function post(payload, headers = {}) {
  return new Request("https://feedback.cobaltfilms.be/api/feedback", {
    method: "POST",
    headers: { "Content-Type": "application/json", ...headers },
    body: typeof payload === "string" ? payload : JSON.stringify(payload),
  });
}

/// A GitHub that records what it was asked.
function fakeGitHub({ refuseLabels = false } = {}) {
  const calls = [];
  globalThis.fetch = async (url, init) => {
    const path = new URL(url).pathname;
    const body = init.body ? JSON.parse(init.body) : null;
    calls.push({ path, method: init.method, auth: init.headers.Authorization, body });
    if (path.endsWith("/installation")) return Response.json({ id: 77 });
    if (path === "/app/installations/77/access_tokens") return Response.json({ token: "ghs_test" });
    if (path.endsWith("/issues")) {
      if (refuseLabels && body.labels) return new Response("{}", { status: 422 });
      return Response.json({ number: 9, html_url: `https://github.com${path.replace("/repos", "")}/9` });
    }
    return new Response("{}", { status: 404 });
  };
  return calls;
}

test("an AlphaDCP report becomes an issue in AlphaDCP's repository", async () => {
  const calls = fakeGitHub();
  const response = await worker.fetch(post({
    kind: "bug", summary: "Import fails", details: "Steps…", app_version: "1.6.13", product: "alphadcp",
  }), env);
  assert.equal(response.status, 200);
  const result = await response.json();
  assert.equal(result.url, "https://github.com/cobaltfilms/AlphaDCP/issues/9");
  const created = calls.find((c) => c.path === "/repos/cobaltfilms/AlphaDCP/issues");
  assert.equal(created.auth, "token ghs_test");
  assert.equal(created.body.title, "[Bug] Import fails");
  assert.deepEqual(created.body.labels, ["from-app", "bug"]);
  assert.match(created.body.body, /AlphaDCP 1\.6\.13/);
  // The installation token is asked for this repository and issues only.
  const minted = calls.find((c) => c.path.endsWith("/access_tokens"));
  assert.deepEqual(minted.body, { repositories: ["AlphaDCP"], permissions: { issues: "write" } });
  assert.match(minted.auth, /^Bearer /);
});

test("an AlphaReplica report goes to AlphaReplica's repository", async () => {
  const calls = fakeGitHub();
  const response = await worker.fetch(post({ summary: "x", product: "alphareplica", app_version: "1.0" }), env);
  assert.equal((await response.json()).url, "https://github.com/cobaltfilms/AlphaReplica/issues/9");
  const created = calls.find((c) => c.path === "/repos/cobaltfilms/AlphaReplica/issues");
  assert.match(created.body.body, /Sent from AlphaReplica 1\.0/);
  const minted = calls.find((c) => c.path.endsWith("/access_tokens"));
  assert.deepEqual(minted.body.repositories, ["AlphaReplica"]);
});

test("an unknown product reports to AlphaSUB", async () => {
  const calls = fakeGitHub();
  await worker.fetch(post({ summary: "x", product: "other" }), env);
  assert.ok(calls.some((c) => c.path === "/repos/cobaltfilms/AlphaSub/issues"));
});

test("labels the repository refuses do not lose the report", async () => {
  const calls = fakeGitHub({ refuseLabels: true });
  const response = await worker.fetch(post({ summary: "x", product: "alphadcp" }), env);
  assert.equal(response.status, 200);
  const issues = calls.filter((c) => c.path.endsWith("/issues"));
  assert.equal(issues.length, 2);
  assert.equal(issues[1].body.labels, undefined);
});

test("paths and e-mail addresses never reach the issue", () => {
  const s = redact("Open /Volumes/DISK/PROJECTS/SomeFilm/DCP/VIDEO_1.mxf and ~/Desktop/notes.txt; " +
    "C:\\Users\\me\\film.xml; mail someone@example.com, see /Users/x/Library");
  assert.equal(s, "Open [path].mxf and [path].txt; [path]; mail [e-mail removed], see [path]");
  const report = normalise({ summary: "Fails on /Volumes/A/B/title.mxf", details: "" });
  assert.equal(report.summary, "Fails on [path].mxf");
});

test("the issue says the reporter is anonymous and paths were removed", () => {
  const issue = issueFor(normalise({ kind: "feature", summary: "Idea", product: "alphadcp" }));
  assert.equal(issue.title, "[Feature] Idea");
  assert.deepEqual(issue.labels, ["from-app", "enhancement"]);
  assert.match(issue.body, /anonymous/);
});

test("empty, oversized, malformed and non-POST requests are refused", async () => {
  fakeGitHub();
  assert.equal((await worker.fetch(post({ summary: " ", details: "" }), env)).status, 422);
  assert.equal((await worker.fetch(post("{"), env)).status, 400);
  assert.equal((await worker.fetch(post({ details: "x".repeat(40000) }), env)).status, 413);
  const get = new Request("https://feedback.cobaltfilms.be/api/feedback");
  assert.equal((await worker.fetch(get, env)).status, 405);
  const other = new Request("https://feedback.cobaltfilms.be/");
  assert.equal((await worker.fetch(other, env)).status, 404);
});

test("the rate limiter turns a burst away", async () => {
  fakeGitHub();
  const limited = { ...env, FEEDBACK_LIMITER: { limit: async () => ({ success: false }) } };
  assert.equal((await worker.fetch(post({ summary: "x" }), limited)).status, 429);
});

test("GitHub failing is a 502, not a silent success", async () => {
  globalThis.fetch = async () => new Response("{}", { status: 500 });
  assert.equal((await worker.fetch(post({ summary: "x" }), env)).status, 502);
});

test("the JWT is RS256, signed by the App key, issued by the App", async () => {
  const jwt = await appJWT("12345", pkcs8, 1_800_000_000);
  const [h, p, sig] = jwt.split(".");
  const decode = (s) => JSON.parse(Buffer.from(s, "base64url").toString());
  assert.deepEqual(decode(h), { alg: "RS256", typ: "JWT" });
  assert.deepEqual(decode(p), { iat: 1_799_999_940, exp: 1_800_000_540, iss: "12345" });
  const verify = createVerify("RSA-SHA256");
  verify.update(`${h}.${p}`);
  assert.ok(verify.verify(publicKey, Buffer.from(sig, "base64url")));
});

test("a PKCS#1 key is refused with what to do", async () => {
  const pkcs1 = privateKey.export({ type: "pkcs1", format: "pem" });
  await assert.rejects(appJWT("1", pkcs1), /convert it to PKCS#8/);
});
