// Helpers of the feedback relay: see worker.js.

export const REPOSITORIES = {
  alphadcp: "cobaltfilms/AlphaDCP",
  alphasub: "cobaltfilms/AlphaSub",
  alphareplica: "cobaltfilms/AlphaReplica",
};

const PRODUCT_NAMES = { alphadcp: "AlphaDCP", alphasub: "AlphaSUB", alphareplica: "AlphaReplica" };

export const LIMITS = { summary: 200, details: 8000, body: 32 * 1024 };

/// The report as it will be published, or null when there is nothing in it.
export function normalise(body) {
  if (!body || typeof body !== "object") return null;
  const text = (v) => (typeof v === "string" ? v : "");
  const summary = redact(oneLine(text(body.summary))).slice(0, LIMITS.summary);
  const details = redact(text(body.details).trim()).slice(0, LIMITS.details);
  if (!summary && !details) return null;
  const product = Object.hasOwn(REPOSITORIES, body.product) ? body.product : "alphasub";
  const kind = body.kind === "feature" ? "feature" : "bug";
  const version = oneLine(text(body.app_version)).slice(0, 40);
  return { product, kind, summary, details, version };
}

/// Absolute paths and e-mail addresses out. A path keeps its file
/// extension, which is often what a bug is about (".mxf", ".xml"), and
/// loses the folders and the name, which are the reporter's.
export function redact(s) {
  return s
    .replace(/[\w.+-]+@[\w-]+(\.[\w-]+)+/g, "[e-mail removed]")
    .replace(/(?:~|\/(?:Users|Volumes|private|var|tmp|home|mnt|media|Library|opt))(?:\/[^\s"'<>|:]*)+/g,
      (match) => {
        // Punctuation that ends the sentence is not part of the path.
        const [, path, tail] = /^(.*?)([.,;:!?)\]]*)$/.exec(match);
        const ext = /\.([A-Za-z0-9]{1,5})$/.exec(path);
        return (ext ? `[path].${ext[1]}` : "[path]") + tail;
      })
    .replace(/\b[A-Za-z]:\\[^\s"'<>|;,]*/g, "[path]");
}

function oneLine(s) {
  return s.replace(/\s+/g, " ").trim();
}

export function issueFor(report) {
  const name = PRODUCT_NAMES[report.product];
  const tag = report.kind === "feature" ? "Feature" : "Bug";
  return {
    title: `[${tag}] ${report.summary || "(no summary)"}`,
    body: [
      report.details || "_(no details)_",
      "",
      "---",
      `_Sent from ${name}${report.version ? " " + report.version : ""} with the in-app report form. ` +
        "The reporter is anonymous: ask here if more is needed. File paths and e-mail " +
        "addresses were removed before publishing._",
    ].join("\n"),
    labels: ["from-app", report.kind === "feature" ? "enhancement" : "bug"],
  };
}

export async function fileIssue(report, env) {
  const repository = REPOSITORIES[report.product];
  const token = await installationToken(repository, env);
  const issue = issueFor(report);
  let response = await github(`/repos/${repository}/issues`, token, "POST", issue);
  // A label the repository lacks makes GitHub refuse the whole issue when the
  // App may not create labels: the report matters more than its labels.
  if (response.status === 422) {
    const { labels, ...bare } = issue;
    response = await github(`/repos/${repository}/issues`, token, "POST", bare);
  }
  if (!response.ok) throw new Error(`create issue: HTTP ${response.status}`);
  return response.json();
}

async function installationToken(repository, env) {
  const jwt = await appJWT(env.GITHUB_APP_ID, env.GITHUB_APP_PRIVATE_KEY);
  const found = await github(`/repos/${repository}/installation`, jwt, "GET", null, "Bearer");
  if (!found.ok) throw new Error(`find installation: HTTP ${found.status}`);
  const { id } = await found.json();
  const minted = await github(`/app/installations/${id}/access_tokens`, jwt, "POST", {
    repositories: [repository.split("/")[1]],
    permissions: { issues: "write" },
  }, "Bearer");
  if (!minted.ok) throw new Error(`installation token: HTTP ${minted.status}`);
  return (await minted.json()).token;
}

/// A GitHub App JWT (RS256), valid ten minutes, backdated a minute for
/// clock drift — the lifetimes GitHub documents.
export async function appJWT(appID, pem, now = Math.floor(Date.now() / 1000)) {
  if (!appID || !pem) throw new Error("GITHUB_APP_ID or GITHUB_APP_PRIVATE_KEY is not set");
  const key = await crypto.subtle.importKey(
    "pkcs8", pemBytes(pem), { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const encode = (o) => base64url(new TextEncoder().encode(JSON.stringify(o)));
  const unsigned = `${encode({ alg: "RS256", typ: "JWT" })}.${encode({
    iat: now - 60, exp: now + 540, iss: String(appID),
  })}`;
  const signature = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(unsigned));
  return `${unsigned}.${base64url(new Uint8Array(signature))}`;
}

function pemBytes(pem) {
  if (pem.includes("BEGIN RSA PRIVATE KEY")) {
    throw new Error("the private key is PKCS#1: convert it to PKCS#8 (README.md)");
  }
  const b64 = pem.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  return Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
}

function base64url(bytes) {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function github(path, token, method, payload, scheme = "token") {
  return fetch(`https://api.github.com${path}`, {
    method,
    headers: {
      Authorization: `${scheme} ${token}`,
      Accept: "application/vnd.github+json",
      "X-GitHub-Api-Version": "2022-11-28",
      "User-Agent": "alpha-feedback-worker",
      ...(payload ? { "Content-Type": "application/json" } : {}),
    },
    body: payload ? JSON.stringify(payload) : undefined,
  });
}

export function json(object, status = 200) {
  return new Response(JSON.stringify(object), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}
