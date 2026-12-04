# CivicCast Brief macOS signing

Dispatch `macos-sign.yml` with a public `scottconverse/civiccast-brief` source tag.
This public organization-owned repository consumes the already-authorized
organization signing secrets on GitHub's native macOS 15 arm64 runners.

The workflow derives the numeric package version from the tag, uses the tagged
source's `ops/macos/build.sh`, signs the produced app inside out, independently
checks every runtime Mach-O before uploading to Apple, builds the Developer ID
Installer package, notarizes, staples, checks Gatekeeper, and runs affected
installed native acceptance. The exact package and final checksum are retained
for 60 days. No source release, merge or deployment is performed here.

No hardened-runtime exception entitlements are applied: bundled CPython and its
extensions are signed together under the same Team ID, with no demonstrated JIT
or unsigned-library requirement in the accepted workflows. Diagnose an observed
failure before changing that policy.

Secrets are supplied only as step environment bindings; decoded credentials and
the temporary runner Keychain are removed by the script's exit trap and an
`always()` cleanup step. Do not store or search for signing credentials locally.

This copies the owner's proven structure from
[CivicCast Lite signing](https://github.com/scottconverse-apps/civiccast-lite-macos-signing),
with CivicCast Brief's own builder and app payload.
