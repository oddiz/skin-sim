# skin-sim

A local flap simulator for plastic surgery: design flaps around a skin lesion, cut, drag
and suture a skin membrane, and see how well the defect closes (tension, distortion); a
tinkerable prototype now, research grade and publishable later.

When a change involves C++, Godot, or build tooling, briefly explain the reasoning and define unfamiliar abbreviations on first use.

## Architecture

- `solver/`: standalone C++17 library holding all the mechanics, with zero Godot
  dependency (SConstruct gives it no Godot include path). Builds and tests headless
  (`solver/tests`); keep it verifiable against reference FEM software and wrappable for
  Python later.
- `extension/`: thin GDExtension layer exposing the solver to Godot as nodes, plus the
  native input bridge (`PointerBridge`: which device sent an event; platform code under
  `extension/src/<platform>/`). No physics.
- `game/`: Godot project. GDScript for UI (built in code under `game/ui/`), input and
  scene logic.

The model (membrane, materials, tethering, prestress) is summarised in README →
[Tissue model](README.md#tissue-model); the solver headers document the rest.

## Constraints

- **Portable**: Windows today, iPhone later, so platform-neutral code only (no
  Windows-only APIs). The C++ builds without exceptions: CDT is compiled with
  `CDT_DISABLE_EXCEPTIONS` and terminates on invalid input, so the mesher feeds it
  valid geometry only (see SConstruct).
- **Desktop and Web alike**: Godot 4.7 standard build (not .NET); the Compatibility
  renderer (`gl_compatibility`) on every platform, so the Web build looks the same;
  godot-cpp 10.x tag built with `api_version="4.7"`. Web: the Emscripten version that
  Godot's official web templates were built with, extensions on, threads off. Input is
  touch first; on desktop the mouse emulates touch.
- **Solver behaviour**: quasi-static Newton with line search and step clamping, a few
  iterations per frame so dragging feels live. Stable at extreme slider values: the skin
  stiffens, the solve never explodes. Tissue parameters live in one struct that may change
  between frames; the solver relaxes to the new equilibrium. Grabs are area-weighted,
  force-capped (Huber) and solved as two extra unknowns each, never a dense block.
  Units: mm, kPa, N.
- **Stored numbers are append-only**: `FlapType` (`solver/include/skinsim/flaps.hpp`),
  `Main.Tool` (`--tool`), `Main.FingerMode` (saved input preferences) and lesion
  kinds (scenario files). Add values at the end; never
  renumber.
- **Comments** explain why, in timeless terms: what the code does and the reason, without
  milestone tags or the history of what was tried.

## Dependencies

Ask the user before adding any dependency. Vendored code stays permissive: no GPL code,
and no Shewchuk's Triangle. Eigen: always define `EIGEN_MPL2_ONLY`, and use its built-in
sparse solvers only (no CHOLMOD, PARDISO or other wrappers). Update `THIRD_PARTY_LICENSES`
with every dependency change. The inventory is `.gitmodules` plus `THIRD_PARTY_LICENSES`.

## Builds and generated files

Recipes: README → [Build](README.md#build), [Windows app](README.md#windows-app-exe) and
[Web version](README.md#web-version); `build.ps1` builds both releases. Toolchain pins
(`GODOT_VERSION`, `EM_VERSION`, `SCONS_VERSION`) live in `.github/workflows/`. Every push
to `main` builds the Windows app and deploys the Web version to Vercel.

Generated: `build/`, `export/`, `game/.godot/` and the compiled libraries in `game/bin/`.
Tracked, keep them: `game/bin/skinsim.gdextension`, and the `.uid` / `.import` files Godot
writes beside scripts and assets (commit a new one with its file).

## Verification

- **Solver**: `scons run_tests`. Cutter or mesher changes: also the opt-in adversarial
  test (README → [Tests](README.md#tests)).
- **Extension**: `scons`, then the headless startup check (README → [Run](README.md#run));
  on a fresh checkout, run the import shown there first.
- **Game**: build the matching debug extension (`scons`), run the startup check, then
  exercise the affected interaction, with a demo flag where one covers it (listed in
  `game/demos.gd`).
- **Web, export or page shell** (`game/export_presets.cfg`, `game/web/shell.html`): follow
  README → [Web version](README.md#web-version) with the pinned Godot and Emscripten:
  `scons platform=web threads=no target=template_release`, then the "Web" export preset
  (extensions on, threads off). Check that `export/web/` holds `index.pck` and
  `libskinsim.web.template_release.wasm32.nothreads.wasm`, and load it from a local HTTP
  server.
- **Docs and comments only**: check links, paths, commands and the final diff; build only
  if something calls for it.

Report each check with its result, and name any check skipped with what blocked it.

## Working rules

- A task is a milestone only when the user designates it one. Then: finish it, run its
  checks, report the results and the manual verification steps, and wait for the user's
  approval before the local milestone commit or the next milestone.
- Any other task: complete the work and report the checks.
- Push or deploy only when the user asks.
- Explain install commands before running them; when a tool is missing, give setup steps.

## Where to look

- Feature behaviour: README → [Controls](README.md#controls),
  [Stitching by hand](README.md#stitching-by-hand),
  [Lesion excision](README.md#lesion-excision-and-defect-closure),
  [Local flaps](README.md#local-flaps), [Looks](README.md#looks-graphics),
  [Scenarios](README.md#scenarios-teaching-cases),
  [Tension map](README.md#reading-the-tension-map), [Wrinkling](README.md#wrinkling).
- Demos and command-line flags: `game/demos.gd`.
- Data formats: [game/scenarios/README.md](game/scenarios/README.md) (teaching cases),
  [game/presets/README.md](game/presets/README.md) (tissue presets).
- Planned work: README → [Planned features](README.md#planned-features).
