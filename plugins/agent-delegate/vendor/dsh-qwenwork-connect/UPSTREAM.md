# Upstream provenance

This directory vendors the runtime files of
[`AlaIchhe/dsh-qwenwork-connect`](https://github.com/AlaIchhe/dsh-qwenwork-connect)
version `3.6.0` (MIT).

- Upstream tag: `v3.6.0`
- Upstream commit: `f9cb232f76af760f584040f513c336fd107393cc`
- npm tarball: `https://registry.npmjs.org/dsh-qwenwork-connect/-/dsh-qwenwork-connect-3.6.0.tgz`
- npm integrity (sha512): `kGxnBaBkrsMYX1pQK2fYcvrADSVzp674meDdDBLljRcu2OTnuJ0OMG6o+bzxBgOtx9MhXfpnDSZmROU+7qgseA==`
- Vendored on: 2026-12-25

Copied from the npm package: `dist/core/index.js`, `dist/host/index.js`,
`dist/client/index.js`, `dist/cli/login.mjs`, `locale/`, `icon.svg`,
`cordis.patch.yml`, `package.json`, and the upstream `LICENSE`.
Development-only `dist/types/`, `*.map`, README, CHANGELOG and docs/assets were
not copied.

Local changes to `package.json`:

- removed `dependencies.undici` so installing the vendored directory does not
  fetch an npm package. Upstream only loads `undici` dynamically for custom VPC
  CA/insecure-TLS endpoints; the normal QwenWork gateway uses built-in `fetch`,
  so those VPC TLS options are unavailable in this vendored copy.
- removed `types` fields that pointed at the omitted `dist/types/` declarations
  and trimmed `files` to the copied files.

The upstream `LICENSE` is kept verbatim in this directory. Copyright (c) 2026
gaoqiaoliangjie666, xiao-hans, AaIchhe.
