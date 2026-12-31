# Third-party notices

## Reloc2 (`reloc-revived`)

The virtual PAC proxy can run the Reloc2 relay as a child process. Reloc2 is a
separate project by Reukix, distributed under the GNU Affero General Public
License v3.0 (AGPL-3.0):

- Source: https://github.com/Reukix/Reloc2
- Pinned revision built by `scripts/build-reloc.sh`:
  `362eb2b5589bd4301f3d82960da3610f519753eb`
- License: `LICENSE` in the Reloc2 repository (AGPL-3.0)

Reloc2 implements the CVE-2026-114015 malformed leaf certificate handshake and
the Apple WLOC response rewriting. The build script clones the pinned source
and compiles a universal macOS binary; it is not part of ProxiRoute's own MIT
licensed source.

If a ProxiRoute package is distributed with the Reloc2 binary inside the app
bundle, the AGPL-3.0 obligations for Reloc2 apply: keep its license and notice,
and provide the corresponding source (or the written offer required by the
license).
