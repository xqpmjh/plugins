#!/usr/bin/env node
// Print the QwenWork account quota/balance from the logged-in CLI credential file as one JSON object.
// Never print credential contents; errors are redacted.
import { parseSiteId, redactSecrets } from "../vendor/dsh-qwenwork-connect/dist/core/index.js";
import { openQwenWorkRuntime, parseQwenWorkOptions } from "./qwenwork-common.mjs";

const TIMEOUT_MS = 10000;

function unavailable(error) {
  console.log(JSON.stringify({ available: false, error }));
  process.exitCode = 1;
}

async function main() {
  let siteId;
  try {
    const opts = parseQwenWorkOptions(process.argv.slice(2));
    if (opts.help) {
      console.log("usage: qwenwork-balance [--site cn|intl]");
      process.exit(0);
    }
    siteId = parseSiteId(opts.site);
    if (!siteId) throw new Error(`unknown site: ${opts.site} (use cn or intl)`);
  } catch (error) {
    unavailable(`qwenwork-balance: ${error.message}`);
    return;
  }

  let runtime;
  let timer;
  try {
    const opened = openQwenWorkRuntime(siteId);
    runtime = opened.runtime;
    const { site, store, credentialPath } = opened;
    const vault = await store.readVault(siteId);
    if (!vault || !Array.isArray(vault.accounts) || vault.accounts.length === 0) {
      unavailable(`not signed in for ${site.label} (${credentialPath})`);
      return;
    }
    const overview = await Promise.race([
      runtime.fetchAccountOverviewCached(true),
      new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error(`balance query timed out after ${TIMEOUT_MS}ms`)), TIMEOUT_MS);
      }),
    ]);
    const quota = overview?.quota ?? {};
    const plan = overview?.plan ?? {};
    const wallets = overview?.wallets ?? {};
    const pick = (v) => (typeof v === "number" && Number.isFinite(v) ? v : null);
    console.log(JSON.stringify({
      available: true,
      source: "qwenwork-account-overview",
      site: siteId,
      remaining: pick(quota.remaining),
      total: pick(quota.total),
      used: pick(quota.used),
      used_percentage: pick(quota.usedPercentage),
      next_reset_at: typeof quota.nextResetAt === "string" && quota.nextResetAt ? quota.nextResetAt : null,
      plan: typeof plan.name === "string" && plan.name ? plan.name : null,
      wallets: {
        dailyBalance: pick(wallets.dailyBalance),
        monthlyBalance: pick(wallets.monthlyBalance),
        longtermBalance: pick(wallets.longtermBalance),
      },
    }));
  } catch (error) {
    const safe = error && error.code === "SCHEMA_INVALID"
      ? `SCHEMA_INVALID: ${redactSecrets(error.message, 300)}`
      : redactSecrets(error, 500);
    unavailable(safe);
  } finally {
    if (timer) clearTimeout(timer);
    runtime?.dispose();
  }
}

await main();
