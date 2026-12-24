# Agent instructions for this Guix channel

## Branches

- `dev` is the primary development branch.
- `prod` is for production-quality packages that are tested and ready for
  public use.
- Do not merge or promote work to `prod` until it has been validated.
- Keep package changes reproducible and document Nonguix or other channel
  dependencies in `.guix-channel`.

## Repository conventions

- Preserve the Guix module layout under `slackwise/packages/`.
- Run `scripts/deb2guix.py update` before publishing updated `.deb` packages
  and verify the version and base32 hash.
- Do not add placeholder versions or hashes to published package definitions.
- Prefer the repository's package and script conventions over adding new
  runtimes; Guile or Bash are appropriate for Guix-channel tooling.
