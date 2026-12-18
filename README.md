<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/fyre-lockup-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="assets/fyre-lockup-light.svg" />
    <img src="assets/fyre-lockup-light.svg" alt="Fyre" width="220" />
  </picture>
</p>

<h1 align="center">fyre-skald</h1>

<p align="center">
  <strong>Native Odin + Vulkan 1.3 + SDL3 Fyre UI client powered by Skald</strong><br />
  <code>text/skald+vml</code> · <code>text/skald+vss</code> · <code>text/vss</code> · <code>client-spec v1.2.0</code> · <code>VML 2.1.0</code> · <code>VSS 1.1.0</code>
</p>

---

## Architecture

`fyre-skald` implements the 4-layer Fyre client architecture backed by [Crane](https://github.com/crana-casa/crane) (`crane-mock v0.3.0`) and [`BuLEEto/Skald`](https://github.com/BuLEEto/Skald) (Odin declarative `View` trees, Vulkan 1.3 dynamic rendering, SDL3, Inter Variable + SFNSMono typography, antialiased vector shapes, and virtualized lists):

| Layer | Package | Purpose |
| :--- | :--- | :--- |
| **Layer 1** | `packages/bridge` (`fyre_bridge`) | Direct Odin C FFI to Zig `libcrane_mock.a`, zero-dependency iterative `FYRE_WIRE_V1` binary wire codec, atomic `Fyre_Node_Store` (u64 wraparound + rollback + unidirectional `edit_revision` drafts), 6-context URL/font/image guards, `Geometry_Snapshot`, debug-only `DevTools_Security_Guard` |
| **Layer 2** | `packages/skald` (`fyre_skald`) | Boot-frozen `Element_Registry` (90+ concrete Skald elements), `Modifier_Parser` (512-entry LRU + DoS budgets + one-way `attr()` across 10 CSS types + §11 context partitioning + lock-free `@supports` probe), native Vulkan `renderer.odin`, analytic spring solver + `prefers-reduced-motion`, 14 WAI-ARIA attributes, 4-tier canonical-origin `<head>` lifecycle templates + async SHA-256 disk cache, binary SFNT `Font_Registry`, 4096×4096-capped `Image_Registry`, 4 privacy-safe capabilities (`fyre.clipboard`, `fyre.filePicker`, `fyre.share`, `fyre.haptics`), debug-only `DevTools_Server` |
| **Layer 3** | `packages/location`<br>`packages/motion`<br>`packages/notifications` | Strictly opt-in, privacy-isolated capabilities (`fyre.geolocation`, `fyre.motion`, `fyre.notifications`). Never imported or linked by Layer 1, Layer 2, showcase, or starter targets |
| **Layer 4** | `packages/showcase`<br>`cmd/showcase`<br>`examples/fyre_starter` | 16-route canonical VML 2.1.0 + VSS 1.1.0 desktop showcase (`fyre-skald`) with WCAG AA Light & Dark themes, menu bar + shortcuts, 3-tab true-monospace syntax-highlighted Source Inspector (`VML` / `skald.vss` / `tokens.vss`), live `fyre.clipboard` Copy, headless `--check` & `--bench`, offscreen 2× HiDPI Vulkan `--snap`, and minimal ~100 LOC Layer-2-only starter app |

## Prerequisites

- **Odin** (`brew install odin` on macOS, or official Odin release)
- **SDL3** (`brew install sdl3`)
- **Vulkan 1.3** (`brew install vulkan-loader molten-vk` on macOS; system Vulkan driver on Linux/Windows)

## Quick Start

```bash
# Run the interactive 16-route Vulkan showcase
./scripts/run-showcase.sh

# Launch directly on /vss in Light theme with the 3-tab Source Inspector open
./scripts/run-showcase.sh --route /vss --theme light --inspector

# Run in Release (-o:speed) mode
./scripts/run-showcase.sh --release

# Render a 2x HiDPI (2560x1600) offscreen Vulkan PNG snapshot
./scripts/run-showcase.sh --route /vss --theme dark --inspector --snap /tmp/fyre-skald.png

# Build and run the minimal Layer-2-only starter app
odin run examples/fyre_starter -collection:fyre=packages -collection:gui=third_party/skald \
  -extra-linker-flags:"-Wl,-rpath,/opt/homebrew/lib"
```

## Verification & Conformance Gates

```bash
# Full Fyre Technology Compatibility Kit (fyre-tck) conformance suite:
# - Layer 1 & Layer 2 Debug tests (0 leaks, -vet -warnings-as-errors)
# - All 15 FYRE_WIRE_V1 valid/invalid binary fixtures, store, VSS, 26x6 security, 7 capabilities
# - Category 11 non-hollow multi-frame interactive UI audit across all 16 routes
./scripts/run-tck-adapter.sh

# Release (-o:speed) builds, 16-route --check, starter --check, 4,000-op --bench,
# Layer-3 privacy isolation audit (import scan + otool -L),
# and Release DevTools/MCP symbol strip audit (nm)
./scripts/benchmark.sh

# Sync vendored crane-mock v0.3.0 artifacts and verify SHA256SUMS
./scripts/sync-crane-mock.sh
```

## Weekly Upstream Skald Pin Updates

[`BuLEEto/Skald`](https://github.com/BuLEEto/Skald) is pre-1.0 and vendored at an exact pinned commit in [`third_party/skald/PIN.txt`](third_party/skald/PIN.txt). Roll forward safely (preserving `fyre_snapshot.odin` and re-running full TCK + Release gates):

```bash
# Bump to latest upstream HEAD and verify all gates
./scripts/update-skald-pin.sh

# Or pin a specific commit SHA
./scripts/update-skald-pin.sh <40-char-sha>
```

## Specifications & Ecosystem

- [Crane Engine (`crana-casa/crane`)](https://github.com/crana-casa/crane)
- [Fyre Client Specification v1.2.0 (`fyre-project/client-spec`)](https://github.com/fyre-project/client-spec)
- [VML 2.1.0 (`fyre-project/vml-spec`)](https://github.com/fyre-project/vml-spec)
- [VSS 1.1.0 (`fyre-project/vss-spec`)](https://github.com/fyre-project/vss-spec)
- [Crane Mock Host v0.3.0 (`fyre-project/crane-mock`)](https://github.com/fyre-project/crane-mock)

## License & Attributions

- **fyre-skald**: MIT — Copyright (c) 2026 Brian Cardarella. See [LICENSE](LICENSE).
- **Skald** (`third_party/skald`): zlib License — see [`third_party/skald/LICENSE`](third_party/skald/LICENSE).
- Embedded **Inter Variable** typeface (SIL OFL 1.1) and **Twemoji** assets (CC-BY-4.0) bundled via Skald.
