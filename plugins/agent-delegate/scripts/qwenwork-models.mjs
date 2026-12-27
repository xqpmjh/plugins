#!/usr/bin/env node
// List QwenWork model IDs from the local credential file (for setting the DSH headless profile default).
import { parseSiteId, redactSecrets } from "../vendor/dsh-qwenwork-connect/dist/core/index.js";
import { openQwenWorkRuntime, parseQwenWorkOptions } from "./qwenwork-common.mjs";

let siteId;
let json;
try {
  const opts = parseQwenWorkOptions(process.argv.slice(2), { allowJson: true });
  if (opts.help) {
    console.log("usage: qwenwork-models [--site cn|intl] [--json]");
    process.exit(0);
  }
  siteId = parseSiteId(opts.site);
  if (!siteId) throw new Error(`unknown site: ${opts.site} (use cn or intl)`);
  json = opts.json;
} catch (error) {
  console.error(`qwenwork-models: ${error.message}`);
  process.exit(1);
}

const { site, store, runtime, credentialPath } = openQwenWorkRuntime(siteId);

try {
  const vault = await store.readVault(siteId);
  if (!vault || !Array.isArray(vault.accounts) || vault.accounts.length === 0) {
    if (json) {
      console.log(JSON.stringify({ siteId, siteLabel: site.label, status: "signed-out", credentialPath }));
    } else {
      console.error(`qwenwork-models: not signed in for ${site.label} (${credentialPath})`);
    }
    process.exitCode = 1;
  } else {
    const models = await runtime.refreshCatalog(true);
    if (!models.length) {
      throw new Error(`no models returned for ${site.label}; check login and connectivity`);
    }
    const rows = models.map((m) => ({
      id: m.id,
      name: m.shortName,
      format: m.format,
      isDefault: m.isDefault === true,
      supportsImages: m.supportsImages === true,
      isReasoning: m.isReasoning === true,
      contextWindow: m.contextWindow,
      billingRate: m.billingRate,
    }));
    if (json) {
      console.log(JSON.stringify({ siteId, siteLabel: site.label, provider: site.provider, models: rows }, null, 2));
    } else {
      for (const m of rows) {
        const flags = [m.isDefault ? "default" : "", m.isReasoning ? "reasoning" : "", m.supportsImages ? "vision" : ""]
          .filter(Boolean)
          .join(",");
        console.log(`${site.provider}/${m.id}\t${m.name}\t${m.format}${flags ? "\t" + flags : ""}`);
      }
    }
  }
} catch (error) {
  const safe = error && error.code === "SCHEMA_INVALID"
    ? `SCHEMA_INVALID: ${redactSecrets(error.message, 300)}`
    : redactSecrets(error, 500);
  console.error(`qwenwork-models: ${safe}`);
  process.exitCode = 1;
} finally {
  runtime.dispose();
}
