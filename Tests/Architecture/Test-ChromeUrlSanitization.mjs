import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const popupPath = new URL('../../ChromeExtension/ChromeExtension_JobTracker/popup.js', import.meta.url);
const popup = readFileSync(popupPath, 'utf8');

const helperStart = popup.indexOf('        const sensitiveParameterPattern =');
const helperEnd = popup.indexOf('\n        function cleanCloneElement', helperStart);
assert.notEqual(helperStart, -1, 'Sensitive URL helper declarations were not found.');
assert.notEqual(helperEnd, -1, 'Sensitive URL helper block did not terminate as expected.');

const helperSource = popup.slice(helperStart, helperEnd);
const context = {
  location: { href: 'https://base.example/' },
  URL,
  URLSearchParams
};
vm.runInNewContext(
  'let removedPersonalFieldCount = 0;\n' + helperSource + '\nthis.sanitizeUrl = sanitizeUrl;',
  context
);

const sanitizeUrl = context.sanitizeUrl;

const queryResult = sanitizeUrl(
  'https://jobs.example/posting/1?ref=linkedin&access_token=secret-access&code=oauth-code&oauth_token=secret-oauth'
);
assert.match(queryResult, /ref=linkedin/);
assert.doesNotMatch(queryResult, /secret-access|oauth-code|secret-oauth|access_token|oauth_token|code=/i);

const directFragmentResult = sanitizeUrl(
  'https://jobs.example/callback#access_token=fragment-secret&state=keep-state'
);
assert.match(directFragmentResult, /state=keep-state/);
assert.doesNotMatch(directFragmentResult, /fragment-secret|access_token/i);

const routeFragmentResult = sanitizeUrl(
  'https://jobs.example/#/oauth/callback?code=route-secret&state=route-state'
);
assert.match(routeFragmentResult, /#\/oauth\/callback\?state=route-state/);
assert.doesNotMatch(routeFragmentResult, /route-secret|code=/i);

const userInfoResult = sanitizeUrl(
  'https://alice:password-secret@jobs.example/posting/2?ref=company'
);
assert.match(userInfoResult, /jobs\.example\/posting\/2\?ref=company/);
assert.doesNotMatch(userInfoResult, /alice|password-secret|@jobs\.example/);

const metadataStart = popup.indexOf('    const metadata = ');
const metadataEnd = popup.indexOf('    let html = data.html;', metadataStart);
assert.notEqual(metadataStart, -1, 'Capture metadata construction was not found.');
assert.notEqual(metadataEnd, -1, 'Capture metadata construction block did not terminate.');
const metadataSource = popup.slice(metadataStart, metadataEnd);
const metadataContext = {
  data: { url: 'https://jobs.example/posting/3?ref=source', capturedAt: '2026-12-11T12:00:00.000Z' },
  escapeHtmlAttribute: value => String(value).replace(/&/g, '&amp;').replace(/"/g, '&quot;')
};
vm.runInNewContext(metadataSource + '\nthis.metadata = metadata;', metadataContext);
assert.ok(metadataContext.metadata.startsWith('\n<meta name="jat-source-url"'), 'Metadata must begin with a real newline, not literal backslash-n text.');
assert.ok(metadataContext.metadata.includes('\n<meta name="jat-captured-at"'), 'Capture timestamp metadata must be on a new line.');

console.log('[PASS] Query credentials, OAuth codes/tokens, direct and route-prefixed fragments, URL userinfo, and metadata newlines.');
