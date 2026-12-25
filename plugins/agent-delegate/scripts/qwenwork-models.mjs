#!/usr/bin/env node
// List QwenWork model IDs from the local credential file (for setting the DSH headless profile default).
import {
  FileCredentialStore,
  SiteRuntime,
  parseSiteId,
  redactSecrets,
  resolveSiteCredentialPath,
  siteOf,
} from "../vendor/dsh-qwenwork-connect/dist/core/index.js";

function parseArgs(argv) {
  let site = process.env.QWENWORK_SITE ?? "cn";
  let json = false;
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--json") json = true;
    else if (arg === "--site") {
      if (i + 1 >= argv.length) throw new Error("--site needs a value (cn|intl)");
      site = argv[++i];
    } else if (arg === "-h" || arg === "--help") {
      console.log("usage: qwenwork-models [--site cn|intl] [--json]");
      process.exit(0);
    } else {
      throw new Error(`unknown argument: ${arg}`);
    }
  }
  const siteId = parseSiteId(site);
  if (!siteId) throw new Error(`unknown site: ${site} (use cn or intl)`);
  return { siteId, json };
}

const { siteId, json } = (() => {
  try {
    return parseArgs(process.argv.slice(2));
  } catch (error) {
    console.error(`qwenwork-models: ${error.message}`);
    process.exit(1);
  }
})();
const site = siteOf(siteId);
const credentialPath = resolveSiteCredentialPath(siteId);
const store = new FileCredentialStore({ pathForSite: () => credentialPath });
const runtime = new SiteRuntime({
  siteId,
  store,
  rawConfig: {
    vpc: {
      caCertPath: process.env.QWENWORK_VPC_CA_CERT ?? "",
      insecureTls: process.env.QWENWORK_VPC_INSECURE_TLS === "1",
    },
  },
});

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
  console.error(`qwenwork-models: ${redactSecrets(error, 500)}`);
  process.exitCode = 1;
} finally {
  runtime.dispose();
}
