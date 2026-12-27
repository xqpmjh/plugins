// Shared QwenWork connector bootstrap for qwenwork-models.mjs and qwenwork-balance.mjs.
import {
  FileCredentialStore,
  SiteRuntime,
  resolveSiteCredentialPath,
  siteOf,
} from "../vendor/dsh-qwenwork-connect/dist/core/index.js";

// Parses --site, --json (when allowed) and --help/-h; throws on unknown arguments.
export function parseQwenWorkOptions(argv, { allowJson = false } = {}) {
  let site = process.env.QWENWORK_SITE ?? "cn";
  let json = false;
  let help = false;
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--site") {
      if (i + 1 >= argv.length) throw new Error("--site needs a value (cn|intl)");
      site = argv[++i];
    } else if (arg === "--json" && allowJson) {
      json = true;
    } else if (arg === "-h" || arg === "--help") {
      help = true;
      break;
    } else {
      throw new Error(`unknown argument: ${arg}`);
    }
  }
  return { site, json, help };
}

// Resolves the site's credential path, credential store and runtime; caller must call runtime.dispose().
export function openQwenWorkRuntime(siteId) {
  const site = siteOf(siteId);
  const credentialPath = resolveSiteCredentialPath(siteId);
  const store = new FileCredentialStore({ pathForSite: () => credentialPath });
  const runtime = new SiteRuntime({
    siteId,
    store,
    rawConfig: {
      vpc: {
        caCertPath: "",
        insecureTls: false,
      },
    },
  });
  return { site, store, runtime, credentialPath };
}
