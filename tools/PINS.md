# Pinned tools (one pinned release each, sha256 written down, from the official page; workspace only; no network after the download)
Downloaded once on 2026-12-22 into `.tools/` (not in git) and `lib/forge-std` (in git). Nothing is installed outside this folder; no daemon runs; `foundry.toml` sets `offline = true`.

| What | Version | From | sha256 | Checked against |
|---|---|---|---|---|
| Foundry (forge, anvil) | v1.11.0 (commit a85487150c92) | https://github.com/foundry-rs/foundry/releases/download/v1.11.0/foundry_v1.11.0_linux_amd64.tar.gz | efd0d8fedb6d8d07c33a66ce3743fe146b63d5f7f673f3e5b77538a0e9088b99 | the release's own `.sha256` file and the digest GitHub lists for the asset: equal |
| forge (extracted) | same | from the archive above | 58d1f651dd8cbb4c12b304d2eb763666d18d29c495582928250f0bf252e2fe78 | - |
| anvil (extracted) | same | from the archive above | 5740ddc7d7c1399926b0d6ef0622eb9aa27cc2091164f879cce521a27a333f2d | - |
| solc | 0.8.39+commit.ce47f2c8 | https://binaries.soliditylang.org/linux-amd64/solc-linux-amd64-v0.8.39+commit.ce47f2c8 | b8b0642d46838575d3177628b685564b52f51f2aee546cb4dce781951d23c666 | the sha256 in the site's `list.json`: equal |
| forge-std (test library, MIT or Apache-2.0) | v1.18.0 (tag commit 429be6ed31a0) | https://github.com/foundry-rs/forge-std/archive/refs/tags/v1.18.0.tar.gz | b2a5b8d16e5b2885117025fd4b5b5c294c61fc0133080f8eb1095bb91867fadc | no published digest for a tag archive; this is what I received |

WHY solc 0.8.39 and not 0.9.0: 0.9.0 is a new major line, released days ago; the 0.8 line is the one the tools and reviewers know. A move to 0.9 is its own change with its own test run.
NOT USED from the archive: cast, chisel, solar (not extracted). anvil is extracted but no test starts it: the tests run on forge's in-process chain.
To set up again: download the three files, compare the sha256, place forge and anvil in `.tools/foundry-v1.11.0/`, solc in `.tools/solc-0.8.39/solc`.
Run: `FOUNDRY_OFFLINE=true .tools/foundry-v1.11.0/forge test`. Build output lands in `.build/` (not in git; remove it when no build needs it).
