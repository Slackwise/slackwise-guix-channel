# Slackwise Guix channel

This repository is a [Guix channel](https://guix.gnu.org/manual/en/html_node/Channels.html).
Its packages are available below the `(slackwise ...)` module namespace, in the
same layout as Nonguix:

```text
.guix-channel
slackwise/
  packages/
    discord.scm
    kernel.scm
    tuning.scm
    vscode.scm
scripts/
```

Add the channel to `~/.config/guix/channels.scm`:

```scheme
(cons*
 (channel
  (name 'slackwise)
  (url "https://github.com/Slackwise/slackwise-guix-channel")
  (branch "dev"))
 %default-channels)
```

The channel depends on Nonguix. Run `guix pull`, then import packages from
modules such as `(slackwise packages kernel)` or
`(slackwise packages vscode)`.

## Contents

- `slackwise/packages/discord.scm`, `vscode.scm` – repackaged official .debs.
- `slackwise/packages/kernel.scm` – Nonguix Linux with the CachyOS BORE
  scheduler and build-target tuning.
- `slackwise/packages/tuning.scm` – rebuild selected packages with
  `-march=native`.
- `scripts/deb2guix.scm` – `update` refreshes versions and hashes from
  `debs.json`; `generate` creates an Electron or Chromium `.deb` package
  module.
- `scripts/nix2guix.scm` – ports a Nixpkgs package using `guix import nix`,
  with a Nix evaluation fallback.
- `scripts/proton-cachyos.scm` – installs CachyOS's prebuilt x86-64-v3 Proton.

Before publishing, run `scripts/deb2guix.scm update` from a machine with
Guile and network access. The Discord and VS Code modules currently contain
placeholder versions and hashes until that updater is run.

The machine-specific package definitions must be tuned and tested on the
target machine. In particular, native CPU tuning should not be reused across
different CPUs.
