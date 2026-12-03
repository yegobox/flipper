#!/usr/bin/env node
// Keep only the newest release on a Firebase Hosting preview channel.
//
//   node scripts/ci/firebase_preview_retention.mjs <site> <channel>
//
// Why: release.yml gives every branch its own preview channel on both
// `flipper-uat` (web) and `flipper-hr`. A new channel keeps its last 10
// releases, about 40 MB each. With a few busy branches that filled the
// project's 10 GB Hosting storage, and every web and HR deploy, live ones
// included, failed with HTTP 429 "exceeded the Hosting storage quota" from
// 2026-11-26 until the channels were trimmed by hand on 2026-12-03. A preview
// only ever needs its latest build, so this sets the channel to keep 1 right
// after each preview deploy. The live channel is never touched.
//
// Auth: FIREBASE_SERVICE_ACCOUNT (the same JSON the deploy step uses). The
// script signs a JWT with its key and swaps it for an access token, using
// Node built-ins only. For a local run, FIREBASE_ACCESS_TOKEN can supply a
// token directly.
//
// Best effort: any failure is printed as a GitHub warning and the script
// exits 0, so a hiccup here never fails a deploy that already succeeded.

import { createSign } from 'node:crypto';
import { pathToFileURL } from 'node:url';

const HOSTING = 'https://firebasehosting.googleapis.com/v1beta1';
const TOKEN_URL = 'https://oauth2.googleapis.com/token';
const SCOPE = 'https://www.googleapis.com/auth/cloud-platform';

/** A short-lived OAuth token for the service account `sa`. */
export async function accessToken(sa, now = Math.floor(Date.now() / 1000)) {
  const b64 = (obj) => Buffer.from(JSON.stringify(obj)).toString('base64url');
  const unsigned = `${b64({ alg: 'RS256', typ: 'JWT' })}.${b64({
    iss: sa.client_email,
    scope: SCOPE,
    aud: TOKEN_URL,
    iat: now,
    exp: now + 600,
  })}`;
  const signature = createSign('RSA-SHA256').update(unsigned).sign(sa.private_key, 'base64url');
  const res = await fetch(TOKEN_URL, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion: `${unsigned}.${signature}`,
    }),
  });
  const body = await res.json();
  if (!res.ok || !body.access_token) {
    throw new Error(`token exchange failed (${res.status}): ${body.error_description || body.error || 'no token'}`);
  }
  return body.access_token;
}

/** Whether `site`/`channel` exists. PATCH would create a missing channel,
 * so a deploy that failed before creating it must not get one here. */
export async function channelExists(site, channel, token) {
  const res = await fetch(`${HOSTING}/sites/${site}/channels/${channel}`, {
    headers: { Authorization: `Bearer ${token}` },
  });
  if (res.status === 404) return false;
  if (!res.ok) {
    const body = await res.json().catch(() => ({}));
    throw new Error(`GET ${site}/${channel} failed (${res.status}): ${body.error?.message || 'unknown'}`);
  }
  return true;
}

/** Sets `site`/`channel` to keep one release. Returns the stored count. */
export async function keepOneRelease(site, channel, token) {
  const url = `${HOSTING}/sites/${site}/channels/${channel}?updateMask=retainedReleaseCount`;
  const res = await fetch(url, {
    method: 'PATCH',
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ retainedReleaseCount: 1 }),
  });
  const body = await res.json();
  if (!res.ok) {
    throw new Error(`PATCH ${site}/${channel} failed (${res.status}): ${body.error?.message || 'unknown'}`);
  }
  return body.retainedReleaseCount;
}

/** The deploy's service account, parsed without echoing it: Node's
 * JSON.parse error quotes the input, which would print part of the key. */
function serviceAccount() {
  try {
    return JSON.parse(process.env.FIREBASE_SERVICE_ACCOUNT || '{}');
  } catch {
    throw new Error('FIREBASE_SERVICE_ACCOUNT is not valid JSON');
  }
}

async function main() {
  const [site, channel] = process.argv.slice(2);
  if (!site || !channel || channel === 'live') {
    console.log(`::warning::preview retention skipped (site=${site || '-'}, channel=${channel || '-'})`);
    return;
  }
  const token = process.env.FIREBASE_ACCESS_TOKEN || (await accessToken(serviceAccount()));
  if (!(await channelExists(site, channel, token))) {
    console.log(`::warning::preview retention skipped: ${site}/${channel} does not exist`);
    return;
  }
  const kept = await keepOneRelease(site, channel, token);
  console.log(`${site}/${channel} keeps ${kept} release(s)`);
}

// Only when run as a script, so importing the helpers fires no request.
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch((e) => {
    console.log(`::warning::preview retention not applied: ${e.message}`);
  });
}
