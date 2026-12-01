import assert from "node:assert/strict";
import { generateKeyPairSync } from "node:crypto";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import {
  assertReleaseTitleReflectsChanges,
  compareVersions,
  defaultSentryURL,
  describeFetchError,
  emptyPayloadSHA256,
  findDeveloperIDIdentity,
  findReleaseNote,
  generateAppcastXML,
  githubRepoFromRemoteURL,
  homebrewCaskToken,
  isRetryableHTTPStatus,
  makeBetaDMGFileName,
  makeDMGFileName,
  makeGitHubReleaseTagName,
  makeHomebrewCaskAuditArgs,
  makeHomebrewCaskBranchName,
  makeHomebrewCaskPullRequestBody,
  makeR2ObjectURL,
  makeR2ObjectKey,
  makeR2StorageObjectKey,
  mergeEnv,
  missingRequiredEnv,
  nextBuildNumberProblem,
  nextReleaseDefaults,
  nextVersionProblem,
  normalizeBetaDMGCustomName,
  normalizeReleaseBackendURL,
  normalizeSparklePrivateKey,
  parseEnvFile,
  parseHomebrewCaskVersion,
  parseReleaseNotes,
  parseSparkleSignatureOutput,
  publicR2URL,
  publishReleaseToBackendEnabled,
  redactEnvValue,
  releaseBackendRequiredEnvNames,
  releaseNotesToMarkdown,
  releaseNotesToHTML,
  resolvePublishedGitHubReleaseArtifact,
  resolveSentryURL,
  requiredEnvNames,
  setAppVersionInProject,
  signR2Request,
  sparklePublicKeyFromPrivateKey,
  updateHomebrewCaskContent,
  validateHomebrewCaskContent,
  validateHomebrewLivecheckOutput,
  validatePublishedGitHubReleaseAsset
} from "../scripts/release-lib.mjs";

test("parses and validates release notes", () => {
  const notes = parseReleaseNotes(JSON.stringify({
    releases: [
      {
        version: "1.2.0",
        title: "TCP Viewer 1.2 Launch",
        features: ["New capture mode"],
        improvements: ["Faster table reload"],
        bugs: ["Fixed export crash"]
      }
    ]
  }));

  assert.equal(findReleaseNote(notes, "1.2.0").features[0], "New capture mode");
  assert.throws(
    () => parseReleaseNotes(JSON.stringify({ releases: [{ version: "1.0" }] })),
    /title string/
  );
  assert.throws(
    () => parseReleaseNotes(JSON.stringify({ releases: [{ version: "1.0", title: "Missing lists" }] })),
    /features string array/
  );
});

test("rejects generic release titles for production publishing", () => {
  const genericRelease = {
    version: "1.3",
    title: "TCP Viewer 1.3 Production Release",
    features: [
      "Custom structured filter presets for saving and reusing packet filters.",
      "Nested sidebar rows for scoped domain and IP packet sources."
    ],
    improvements: [],
    bugs: []
  };
  const descriptiveRelease = {
    ...genericRelease,
    title: "TCP Viewer 1.3 Custom Filters and Sidebar Refinements"
  };

  assert.throws(
    () => assertReleaseTitleReflectsChanges(genericRelease),
    /title "TCP Viewer 1\.3 Production Release" is too generic/
  );
  assert.doesNotThrow(() => assertReleaseTitleReflectsChanges(descriptiveRelease));
});

test("generates Sparkle appcast XML from structured notes", () => {
  const xml = generateAppcastXML({
    version: "1.2.0",
    buildNumber: "42",
    downloadURL: "https://downloads.example.com/tcpviewer_1.2.0_42.dmg",
    signature: {
      edSignature: "abc123",
      length: "12345"
    },
    releaseNote: {
      version: "1.2.0",
      title: "Packet Inspector Launch",
      features: ["New <feature>"],
      improvements: [],
      bugs: []
    },
    bundleId: "com.example.tcpviewer",
    pubDate: new Date("2026-05-10T12:00:00Z")
  });

  assert.match(xml, /<title>Packet Inspector Launch<\/title>/);
  assert.match(xml, /<sparkle:version>42<\/sparkle:version>/);
  assert.match(xml, /<sparkle:minimumSystemVersion>15.0<\/sparkle:minimumSystemVersion>/);
  assert.match(xml, /sparkle:edSignature="abc123"/);
  assert.match(xml, /New &lt;feature&gt;/);
});

test("builds R2 keys and public URLs", () => {
  assert.equal(
    makeR2ObjectKey({
      releaseType: "beta",
      version: "1.2.0",
      buildNumber: "42",
      timestamp: "20260510T120000Z",
      fileName: "tcpviewer_1.2.0_42_qa.dmg"
    }),
    "beta/tcpviewer_1.2.0_42_qa.dmg"
  );
  assert.equal(
    makeR2ObjectKey({ releaseType: "production", version: "1.2.0", buildNumber: "42" }),
    "production/1.2.0/42/tcpviewer_1.2.0_42.dmg"
  );
  assert.equal(
    publicR2URL("https://downloads.example.com/", "production/1.2.0/42/tcpviewer_1.2.0_42.dmg"),
    "https://downloads.example.com/production/1.2.0/42/tcpviewer_1.2.0_42.dmg"
  );
  assert.equal(
    publicR2URL("https://downloads.example.com/release", "beta/tcpviewer_1.2.0_42_qa.dmg"),
    "https://downloads.example.com/release/beta/tcpviewer_1.2.0_42_qa.dmg"
  );
  assert.equal(
    makeR2StorageObjectKey("https://downloads.example.com/release", "beta/tcpviewer_1.2.0_42_qa.dmg"),
    "release/beta/tcpviewer_1.2.0_42_qa.dmg"
  );
});

test("signs direct R2 requests without exposing the secret key", () => {
  const url = makeR2ObjectURL({
    accountId: "abc123",
    bucket: "tcpviewer",
    objectKey: "production/1.2.0/42/tcp viewer.dmg"
  });
  const headers = signR2Request({
    method: "HEAD",
    url,
    accessKeyId: "test-access",
    secretAccessKey: "example-private-value",
    payloadHash: emptyPayloadSHA256,
    now: new Date("2026-05-25T01:02:03.000Z")
  });

  assert.equal(url.href, "https://abc123.r2.cloudflarestorage.com/tcpviewer/production/1.2.0/42/tcp%20viewer.dmg");
  assert.equal(headers["x-amz-date"], "20260525T010203Z");
  assert.equal(headers.authorization, "AWS4-HMAC-SHA256 Credential=test-access/20260525/auto/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=31e10693839d229ca9c3be973d27cafafc0d0d29195b92a6197e9abea7623e00");
  assert.ok(!headers.authorization.includes("example-private-value"));
});

test("builds versioned DMG file names", () => {
  assert.equal(
    makeDMGFileName({ version: "1.2.0", buildNumber: "42" }),
    "tcpviewer_1.2.0_42.dmg"
  );
  assert.equal(
    makeBetaDMGFileName({ version: "1.2.0", buildNumber: "42", customName: "QA build" }),
    "tcpviewer_1.2.0_42_QA_build.dmg"
  );
  assert.equal(normalizeBetaDMGCustomName(" rc_1 "), "rc_1");
  assert.throws(() => makeDMGFileName({ version: "1.2.0", buildNumber: "../42" }), /Build number/);
  assert.throws(() => makeBetaDMGFileName({ version: "1.2.0", buildNumber: "42", customName: "../secret" }), /custom name/i);
  assert.throws(
    () => makeR2ObjectKey({
      releaseType: "beta",
      version: "1.2.0",
      buildNumber: "42",
      timestamp: "20260510T120000Z",
      fileName: "../tcpviewer_1.2.0_42.dmg"
    }),
    /plain \.dmg file name/
  );
});

test("updates Homebrew Cask metadata and migrates the CLI stanza", () => {
  const cask = [
    'cask "tcp-viewer" do',
    '  version "1.9.0,30"',
    `  sha256 "${"a".repeat(64)}"`,
    "",
    "  depends_on arch: :arm64",
    "",
    '  app "TCP Viewer.app"',
    '  binary "#{appdir}/TCP Viewer.app/Contents/MacOS/tcpviewer-cli"',
    "end",
    ""
  ].join("\n");
  const updated = updateHomebrewCaskContent(cask, {
    version: "1.10.0",
    buildNumber: "31",
    sha256: "B".repeat(64)
  });
  const existingCaskWithoutCLI = cask.replace(/  binary .*\n/, "");
  const migrated = updateHomebrewCaskContent(existingCaskWithoutCLI, {
    version: "1.10.0",
    buildNumber: "31",
    sha256: "B".repeat(64)
  });

  assert.deepEqual(parseHomebrewCaskVersion(updated), { version: "1.10.0", buildNumber: "31" });
  assert.match(updated, new RegExp(`sha256 "${"b".repeat(64)}"`));
  assert.match(updated, /app "TCP Viewer\.app"/);
  assert.match(updated, /binary "#\{appdir\}\/TCP Viewer\.app\/Contents\/MacOS\/tcpviewer-cli"/);
  assert.match(updated, /depends_on arch: :arm64/);
  assert.deepEqual(
    validateHomebrewCaskContent(existingCaskWithoutCLI, { allowMissingCLI: true }),
    { version: "1.9.0", buildNumber: "30" }
  );
  assert.equal(
    migrated.match(/binary "#\{appdir\}\/TCP Viewer\.app\/Contents\/MacOS\/tcpviewer-cli"/g)?.length,
    1
  );
  assert.deepEqual(validateHomebrewCaskContent(migrated), { version: "1.10.0", buildNumber: "31" });
  assert.equal(homebrewCaskToken, "tcp-viewer");
  assert.equal(makeHomebrewCaskBranchName({ version: "1.10.0", buildNumber: "31" }), "tcpviewer-1.10.0-31");
  assert.throws(
    () => updateHomebrewCaskContent(cask, { version: "../1.10.0", buildNumber: "31", sha256: "b".repeat(64) }),
    /Homebrew Cask version/
  );
  assert.throws(
    () => updateHomebrewCaskContent(cask, { version: "1.10.0", buildNumber: "31", sha256: "invalid" }),
    /SHA-256/
  );
  assert.throws(
    () => validateHomebrewCaskContent(cask.replace("  depends_on arch: :arm64\n", "")),
    /Apple Silicon/
  );
  assert.throws(
    () => validateHomebrewCaskContent(cask.replace('cask "tcp-viewer"', 'cask "tcpviewer"')),
    /tcp-viewer token/
  );
  assert.throws(
    () => validateHomebrewCaskContent(cask.replace(/  binary .*\n/, "")),
    /bundled tcpviewer-cli/
  );
});

test("ships an initial Homebrew Cask template for the ARM64 release", () => {
  const content = readFileSync(new URL("../scripts/homebrew/tcp-viewer.rb", import.meta.url), "utf8");
  const documentation = readFileSync(new URL("../scripts/homebrew/README.md", import.meta.url), "utf8");

  assert.deepEqual(validateHomebrewCaskContent(content), { version: "0.0.0", buildNumber: "0" });
  assert.match(content, /depends_on macos: :sequoia/);
  assert.match(content, /homepage "https:\/\/tcpviewer\.proxyman\.com\/"/);
  assert.match(content, /strategy :sparkle/);
  assert.match(content, /uninstall launchctl: "com\.proxyman\.tcpviewer\.helpertool"/);
  assert.match(content, /binary "#\{appdir\}\/TCP Viewer\.app\/Contents\/MacOS\/tcpviewer-cli"/);
  assert.doesNotMatch(content, /verified:/);
  assert.match(documentation, /brew tap --force homebrew\/cask/);
  assert.match(documentation, /--homebrew-install-tested/);
});

test("recognizes supported GitHub remote URLs", () => {
  assert.equal(githubRepoFromRemoteURL("git@github.com:Homebrew/homebrew-cask.git"), "homebrew/homebrew-cask");
  assert.equal(githubRepoFromRemoteURL("https://github.com/ProxymanApp/homebrew-cask"), "proxymanapp/homebrew-cask");
  assert.equal(githubRepoFromRemoteURL("ssh://git@github.com/ProxymanApp/homebrew-cask.git"), "proxymanapp/homebrew-cask");
  assert.equal(githubRepoFromRemoteURL("https://example.com/Homebrew/homebrew-cask.git"), null);
});

test("builds Homebrew validation and pull request metadata", () => {
  assert.deepEqual(
    makeHomebrewCaskAuditArgs({ isInitialCask: true }),
    ["audit", "--cask", "--online", "--new", "tcp-viewer"]
  );
  assert.deepEqual(
    makeHomebrewCaskAuditArgs({ isInitialCask: false }),
    ["audit", "--cask", "--online", "tcp-viewer"]
  );

  const pullRequestTemplate = [
    "-----",
    "",
    "<!-- Do not tick a checkbox if you haven’t performed its action. -->",
    "",
    "After making any changes to a cask, existing or new, verify:",
    "",
    "- [ ] The submission is for [a stable version](https://docs.brew.sh/Acceptable-Casks#stable-versions) or [documented exception](https://docs.brew.sh/Acceptable-Casks#but-there-is-no-stable-version).",
    "- [ ] `brew audit --cask --online <cask>` is error-free.",
    "- [ ] `brew style --fix <cask>` reports no offenses.",
    "",
    "Additionally, if adding a new cask:",
    "",
    "- [ ] Named the cask according to the [token reference](https://docs.brew.sh/Cask-Cookbook#token-reference).",
    "- [ ] Checked the cask was not [already refused](https://github.com/search?q=refused).",
    "- [ ] `brew audit --cask --new <cask>` worked successfully.",
    "- [ ] `HOMEBREW_NO_INSTALL_FROM_API=1 brew install --cask <cask>` worked successfully.",
    "- [ ] `brew uninstall --cask <cask>` worked successfully.",
    "",
    "-----",
    "",
    "- [ ] I did not use AI/LLM to create this PR, or I disclosed the tool/model below and reviewed its output.",
    "",
    "<!-- If AI was used, explain below how it was used and how you verified the changes. -->",
    "",
    "-----",
    ""
  ].join("\n");
  const initialBody = makeHomebrewCaskPullRequestBody({
    template: pullRequestTemplate,
    isInitialCask: true,
    githubMetrics: { stars: 163, forks: 7, watchers: 0 }
  });
  assert.match(initialBody, /brew install --cask <cask>/);
  assert.match(initialBody, /163 stars, 7 forks, 0 watchers/);
  assert.match(initialBody, /AI\/LLM disclosure: OpenAI Codex assisted/);
  assert.match(initialBody, /<!-- Do not tick a checkbox/);
  for (const checkbox of pullRequestTemplate.split("\n").filter((line) => line.startsWith("- [ ] "))) {
    assert.ok(initialBody.includes(checkbox.replace("- [ ] ", "- [x] ")));
  }

  const updateBody = makeHomebrewCaskPullRequestBody({
    template: pullRequestTemplate,
    isInitialCask: false
  });
  assert.doesNotMatch(updateBody, /brew install --cask tcp-viewer/);
  assert.match(updateBody, /- \[ \] `brew uninstall --cask <cask>`/);
  assert.match(updateBody, /- \[x\] `brew audit --cask --online <cask>`/);
  assert.match(updateBody, /- \[x\] I did not use AI\/LLM/);
  assert.throws(
    () => makeHomebrewCaskPullRequestBody({ template: pullRequestTemplate, isInitialCask: true }),
    /GitHub metrics/
  );
  assert.throws(
    () => makeHomebrewCaskPullRequestBody({ template: "missing checklist", isInitialCask: false }),
    /missing its checklist/
  );

  const livecheck = JSON.stringify([{
    cask: "tcp-viewer",
    version: { current: "1.12.0,36", latest: "1.12.0,36", outdated: false }
  }]);
  assert.doesNotThrow(() => validateHomebrewLivecheckOutput(livecheck, "1.12.0,36"));
  assert.throws(
    () => validateHomebrewLivecheckOutput(livecheck, "1.13.0,37"),
    /current and latest/
  );
  assert.throws(() => validateHomebrewLivecheckOutput("not json", "1.12.0,36"), /valid JSON/);
});

test("validates the published DMG used by a Homebrew-only release", () => {
  const release = {
    tagName: "v1.12.0",
    isDraft: false,
    isPrerelease: false,
    assets: [{
      name: "tcpviewer_1.12.0_36.dmg",
      size: 45_209_211,
      digest: `sha256:${"a".repeat(64)}`
    }]
  };
  const expected = {
    tagName: "v1.12.0",
    assetName: "tcpviewer_1.12.0_36.dmg"
  };

  assert.deepEqual(validatePublishedGitHubReleaseAsset(release, expected), {
    name: "tcpviewer_1.12.0_36.dmg",
    size: 45_209_211,
    sha256: "a".repeat(64)
  });
  assert.deepEqual(resolvePublishedGitHubReleaseArtifact(release), {
    tagName: "v1.12.0",
    version: "1.12.0",
    buildNumber: "36",
    dmgFileName: "tcpviewer_1.12.0_36.dmg",
    size: 45_209_211,
    sha256: "a".repeat(64)
  });
  assert.throws(
    () => validatePublishedGitHubReleaseAsset({ ...release, isDraft: true }, expected),
    /published production release/
  );
  assert.throws(
    () => validatePublishedGitHubReleaseAsset({ ...release, assets: [] }, expected),
    /exactly one/
  );
  assert.throws(
    () => validatePublishedGitHubReleaseAsset({
      ...release,
      assets: [{ ...release.assets[0], digest: null }]
    }, expected),
    /SHA-256 digest/
  );
  assert.throws(
    () => resolvePublishedGitHubReleaseArtifact({
      ...release,
      tagName: "latest"
    }),
    /must start with v/
  );
  assert.throws(
    () => resolvePublishedGitHubReleaseArtifact({
      ...release,
      assets: [{ ...release.assets[0], name: "tcpviewer_1.11.0_35.dmg" }]
    }),
    /exactly one production DMG/
  );
});

test("parses xcconfig-style env files and redacts secrets", () => {
  const parsed = parseEnvFile([
    "TCPVIEWER_APPCAST_URL=https:/$()/updates.example.com/appcast.xml",
    "TCPVIEWER_R2_SECRET_ACCESS_KEY=placeholder-value",
    "// ignored comment"
  ].join("\n"));

  assert.equal(parsed.TCPVIEWER_APPCAST_URL, "https://updates.example.com/appcast.xml");
  assert.equal(redactEnvValue("TCPVIEWER_R2_SECRET_ACCESS_KEY", parsed.TCPVIEWER_R2_SECRET_ACCESS_KEY), "<redacted>");
  assert.equal(redactEnvValue("TCPVIEWER_APPCAST_URL", parsed.TCPVIEWER_APPCAST_URL), "https://updates.example.com/appcast.xml");
});

test("normalizes Sparkle private keys without leaking copied prompt markers", () => {
  const key = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
  assert.equal(normalizeSparklePrivateKey(`${key}%`), key);
  assert.throws(
    () => normalizeSparklePrivateKey("not a valid key"),
    /base64 EdDSA private key/
  );
});

test("validates release env names without leaking values", () => {
  const env = mergeEnv({ TCPVIEWER_DEVELOPMENT_TEAM: "ABCDE12345" }, {});
  const missing = missingRequiredEnv(env, requiredEnvNames("production"));

  assert.ok(missing.includes("TCPVIEWER_EXPECTED_BUNDLE_ID"));
  assert.ok(missing.includes("TCPVIEWER_R2_SECRET_ACCESS_KEY"));
  assert.ok(missing.includes("TCPVIEWER_NOTARIZATION_USERNAME"));
  assert.ok(missing.includes("SENTRY_AUTH_TOKEN"));
  assert.ok(!missing.includes("TCPVIEWER_NOTARY_KEYCHAIN_PROFILE"));
});

test("documents required release env values with safe placeholders", () => {
  const content = readFileSync(new URL("../.env.example", import.meta.url), "utf8");
  const parsed = parseEnvFile(content);
  const documentedNames = [
    ...requiredEnvNames("production"),
    "SENTRY_URL",
    "TCPVIEWER_PUBLISH_RELEASE_TO_BACKEND",
    ...releaseBackendRequiredEnvNames,
    "TCPVIEWER_HOMEBREW_CASK_REPO"
  ];

  assert.doesNotMatch(content, /^\s*\/\//m);
  for (const name of documentedNames) {
    assert.ok(Object.hasOwn(parsed, name), `${name} should be documented in .env.example`);
  }

  for (const [name, value] of Object.entries(parsed)) {
    if (/SECRET|PRIVATE|PASSWORD|TOKEN|KEY/i.test(name) && value) {
      assert.match(value, /^replace-with-/);
    }
  }
  assert.equal(parsed.SENTRY_URL, defaultSentryURL);
});

test("defaults sentry-cli uploads to the self-hosted Sentry server", () => {
  assert.equal(defaultSentryURL, "https://sentry.proxyman.com");
  assert.equal(resolveSentryURL({}), defaultSentryURL);
  assert.equal(resolveSentryURL({ SENTRY_URL: "  " }), defaultSentryURL);
  assert.equal(resolveSentryURL(mergeEnv({}, { SENTRY_URL: "https:/$()/sentry.proxyman.com/" })), defaultSentryURL);
  assert.equal(resolveSentryURL({ SENTRY_URL: "https://sentry.example.com/" }), "https://sentry.example.com");
  assert.ok(!requiredEnvNames("production").includes("SENTRY_URL"));

  assert.throws(() => resolveSentryURL({ SENTRY_URL: "http://sentry.proxyman.com" }), /must use https/);
  assert.throws(() => resolveSentryURL({ SENTRY_URL: "sentry.proxyman.com" }), /valid HTTPS URL/);
});

test("validates optional release backend publishing env", () => {
  assert.equal(publishReleaseToBackendEnabled({}), false);
  assert.equal(publishReleaseToBackendEnabled({ TCPVIEWER_PUBLISH_RELEASE_TO_BACKEND: "yes" }), true);
  assert.equal(publishReleaseToBackendEnabled({ TCPVIEWER_PUBLISH_RELEASE_TO_BACKEND: "off" }), false);
  assert.throws(
    () => publishReleaseToBackendEnabled({ TCPVIEWER_PUBLISH_RELEASE_TO_BACKEND: "maybe" }),
    /TCPVIEWER_PUBLISH_RELEASE_TO_BACKEND/
  );

  assert.equal(normalizeReleaseBackendURL("http://localhost:3000/"), "http://localhost:3000");
  assert.equal(normalizeReleaseBackendURL("https://api.example.com/releases"), "https://api.example.com/releases");
  assert.throws(() => normalizeReleaseBackendURL("file:///tmp/releases"), /http or https/);

  const missing = missingRequiredEnv(
    { TCPVIEWER_RELEASE_BACKEND_URL: "http://localhost:3000" },
    releaseBackendRequiredEnvNames
  );
  assert.deepEqual(missing, ["TCPVIEWER_RELEASE_BACKEND_SCRIPT_SECRET"]);
});

test("classifies transient release HTTP failures", () => {
  assert.equal(isRetryableHTTPStatus(408), true);
  assert.equal(isRetryableHTTPStatus(429), true);
  assert.equal(isRetryableHTTPStatus(500), true);
  assert.equal(isRetryableHTTPStatus(403), false);
});

test("describes nested fetch failures for release diagnostics", () => {
  const error = new TypeError("fetch failed", {
    cause: Object.assign(new Error("socket closed"), { code: "UND_ERR_SOCKET" })
  });

  assert.equal(describeFetchError(error), "fetch failed | UND_ERR_SOCKET: socket closed");
});

test("parses Sparkle signing output", () => {
  assert.deepEqual(
    parseSparkleSignatureOutput('sparkle:edSignature="sig" length="99"'),
    { edSignature: "sig", length: "99" }
  );
});

test("renders only the release-note sections that have entries", () => {
  assert.equal(
    releaseNotesToHTML({
      version: "1.2.0",
      title: "TCP Viewer 1.2 Launch",
      features: [],
      improvements: ["Better release checks"],
      bugs: []
    }),
    "<h1>TCP Viewer 1.2 Launch</h1><h2>Improvements</h2><ul><li>Better release checks</li></ul>"
  );

  assert.equal(
    releaseNotesToHTML({
      version: "1.2.0",
      title: "TCP Viewer 1.2 Launch",
      features: ["New <capture> mode"],
      improvements: [],
      bugs: ["Fixed: Crash on launch"]
    }),
    "<h1>TCP Viewer 1.2 Launch</h1>"
      + "<h2>Features</h2><ul><li>New &lt;capture&gt; mode</li></ul>"
      + "<h2>Bug Fixes</h2><ul><li>Fixed: Crash on launch</li></ul>"
  );
});

test("formats GitHub release metadata from release notes", () => {
  const release = {
    version: "1.2.0",
    title: "TCP Viewer 1.2 Launch",
    features: ["New capture mode"],
    improvements: ["Better\nrelease checks"],
    bugs: []
  };

  assert.equal(makeGitHubReleaseTagName(release.version), "v1.2.0");
  assert.throws(() => makeGitHubReleaseTagName("../1.2.0"), /GitHub release version/);
  assert.equal(
    releaseNotesToMarkdown(release),
    [
      "## Features",
      "- New capture mode",
      "",
      "## Improvements",
      "- Better release checks",
      ""
    ].join("\n")
  );
});

test("suggests the next production version and build number", () => {
  assert.equal(compareVersions("1.10.0", "1.9.0"), 1);
  assert.equal(compareVersions("1.2", "1.2.0"), 0);
  assert.equal(compareVersions("1.2.0", "1.22.1"), -1);

  const latest = { latestVersion: "1.26.0", latestBuild: "126" };
  assert.deepEqual(
    nextReleaseDefaults({ projectVersion: "1.26.0", projectBuild: "126", ...latest }),
    { version: "1.27.0", buildNumber: "127" }
  );
  // A version commit from a release that stopped before publishing is suggested again.
  assert.deepEqual(
    nextReleaseDefaults({ projectVersion: "1.26.1", projectBuild: "127", ...latest }),
    { version: "1.26.1", buildNumber: "127" }
  );
  assert.deepEqual(
    nextReleaseDefaults({ projectVersion: "1.27.0", projectBuild: "120", ...latest }),
    { version: "1.27.0", buildNumber: "127" }
  );
});

test("accepts only versions and build numbers newer than the published release", () => {
  assert.equal(nextVersionProblem("1.27.0", "1.26.0"), null);
  assert.equal(nextVersionProblem("1.26.1", "1.26.0"), null);
  assert.match(nextVersionProblem("1.26.0", "1.26.0"), /isn't newer/);
  assert.match(nextVersionProblem("1.25.9", "1.26.0"), /isn't newer/);
  assert.match(nextVersionProblem("v1.27.0", "1.26.0"), /looks like/);
  assert.match(nextVersionProblem("1.27.0-beta", "1.26.0"), /looks like/);

  assert.equal(nextBuildNumberProblem("127", "126"), null);
  assert.match(nextBuildNumberProblem("126", "126"), /isn't newer/);
  assert.match(nextBuildNumberProblem("0127", "126"), /whole number/);
  assert.match(nextBuildNumberProblem("12a", "126"), /whole number/);
});

test("sets the version only in the app target's build configurations", () => {
  const configuration = (id, name, bundleId, version, build) => [
    `\t\t${id} /* ${name} */ = {`,
    "\t\t\tisa = XCBuildConfiguration;",
    "\t\t\tbuildSettings = {",
    `\t\t\t\tCURRENT_PROJECT_VERSION = ${build};`,
    `\t\t\t\tMARKETING_VERSION = ${version};`,
    `\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = ${bundleId};`,
    "\t\t\t};",
    `\t\t\tname = ${name};`,
    "\t\t};"
  ].join("\n");
  const project = [
    configuration("A1", "Debug", "com.example.app", "1.26.0", "126"),
    configuration("A2", "Release", "com.example.app", "1.26.0", "126"),
    configuration("B1", "Release", "\"com.example.app-cli\"", "1.26.0", "126"),
    configuration("C1", "Release", "com.example.app.helper", "1.0", "1")
  ].join("\n");

  const updated = setAppVersionInProject(project, { bundleId: "com.example.app", version: "1.27.0", buildNumber: "127" });
  assert.equal(updated.match(/MARKETING_VERSION = 1\.27\.0;/g).length, 2);
  assert.equal(updated.match(/CURRENT_PROJECT_VERSION = 127;/g).length, 2);
  assert.match(updated, /B1[\s\S]*MARKETING_VERSION = 1\.26\.0;[\s\S]*com\.example\.app-cli/);
  assert.match(updated, /MARKETING_VERSION = 1\.0;/);

  assert.throws(
    () => setAppVersionInProject(project, { bundleId: "com.example.missing", version: "1.27.0", buildNumber: "127" }),
    /no build configuration/
  );
  assert.throws(
    () => setAppVersionInProject(project, { bundleId: "com.example.app", version: "1.27.0;", buildNumber: "127" }),
    /Invalid app version/
  );
});

test("matches the Sparkle private key with the app's public key", () => {
  // A throwaway key pair made for this test only; real keys stay in the ignored .env and xcconfig files.
  const { privateKey, publicKey } = generateKeyPairSync("ed25519");
  const seed = Buffer.from(privateKey.export({ format: "jwk" }).d, "base64url").toString("base64");
  const expected = Buffer.from(publicKey.export({ format: "jwk" }).x, "base64url").toString("base64");

  assert.equal(sparklePublicKeyFromPrivateKey(seed), expected);
  assert.throws(() => sparklePublicKeyFromPrivateKey("not a key"), /TCPVIEWER_SPARKLE_PRIVATE_ED_KEY/);
});

test("finds exactly one Developer ID Application identity for the team", () => {
  const hash = "0123456789ABCDEF0123456789ABCDEF01234567";
  const output = [
    `  1) ${hash} "Developer ID Application: Example LLC (ABCDE12345)"`,
    '  2) FEDCBA9876543210FEDCBA9876543210FEDCBA98 "Apple Development: Example (ABCDE12345)"',
    "     2 valid identities found"
  ].join("\n");
  const options = { identity: "Developer ID Application: Example LLC", teamId: "ABCDE12345" };

  assert.equal(findDeveloperIDIdentity(output, options), hash);
  assert.throws(() => findDeveloperIDIdentity(output, { ...options, teamId: "ZZZZZ99999" }), /No valid Developer ID/);
  assert.throws(
    () => findDeveloperIDIdentity(`${output}\n  3) ${hash.replace("0", "1")} "Developer ID Application: Example LLC (ABCDE12345)"`, options),
    /More than one/
  );
});
