# Film simulation: notes for developers

A photo is developed to a negative on a simulated film and printed on a simulated paper, spectrally, on the GPU. The engine that does it is someone else's, vendored; the window and the document side are Compositor's.

## Where things are

| | |
| --- | --- |
| `Compositor/Film/` | Compositor's side: `FilmContract.swift` (the types the three parts share), `FilmRenderer.swift` and the `FilmRender*` and `FilmCatalog` files (the engine bridge), `EditorSession+Film.swift` (the layer read, and the render put back), `FilmLab*.swift` (the window) |
| `Compositor/ThirdParty/SpektraEngine/` | the engine: C++20 and metal-cpp behind a C ABI. The comments in `include/spektralab/spk_engine.h` are its specification |
| `Compositor/Resources/SpektraData.bundle/` | film and paper profiles (`profiles/`), constants, LUTs, and the Metal kernels (`shaders/`) |

## Where the engine came from

[SpektraLab](https://github.com/JamesQiu2005/SpektraLab) (GPL-3.0-or-later) at commit `9eb06d8cedc3edeeb27d9cb3e47f73b101aa342b` (`SpektraEngine-commit.txt`). Its engine is a C++/Metal implementation derived from [spektrafilm](https://github.com/andreavolpato/spektrafilm) by Andrea Volpato. "SpektraLab" is their trademark: credit it, but don't use it as a name in the UI or in Compositor's own identifiers.

Because the engine is linked into the app, a build that has it is distributed under GPL-3.0-or-later. See [NOTICE.md](../NOTICE.md); the attributions that ship are in `Compositor/Resources/ThirdPartyNotices.txt` and `Credits.rtf`.

## What was taken and what was patched

From upstream's `engine/`: `include/`, `src/core`, `src/pipeline` (without `windows_unported.cpp`), the Metal half of `src/gpu`, and the `Foundation`, `Metal` and `QuartzCore` headers of `third_party/metal-cpp`. Left out: the Vulkan and Windows code, `src/desktop` and `src/io`. The app feeds the engine pixels it has decoded itself.

The data bundle is upstream's `engine/resources` and `engine/resources_product` laid over each other, the app's `DIView-Cineon-to-ProPhoto.cube`, `engine/src/shaders`, and `film_grain.json`: the `grain` of each film in the app's `StockCatalog.json`, the `grain_amount` that renders the granularity its maker publishes. spektrafilm's 8 print profiles carry one key of SpektraLab's, `data/edr_tone_map`; `SpektraData.bundle/CHANGELOG.txt` records such changes, as spektrafilm's license asks. Not copied: `resources/io/sRGB.icc` and `resources_product/`'s `neutral_print_filters.json`, which the macOS engine doesn't read, and `paper_grades.json`, whose seven rows are in `FilmCatalog.paperGrades`.

The patches:

- `src/gpu/metal_gpu.cpp` compiles the kernels from source (below), and returns an error for a result past the texture limit, which Metal would assert on. Marked `// Compositor:`.
- `src/core/curves.cpp` is `spk_curves.cpp`: two files in one target can't both build to `Curves.o`, and `Curves.swift` was there first.
- `shaders/*.metal` are `*.metalsrc`, unchanged inside, so Xcode copies them rather than building them.
- `src/pipeline/engine.cpp` and the header add `spk_diffuse`, the camera's diffusion filter with no film behind it, for Filter › Diffusion Filter (`Compositor/Document/DiffusionFilter.swift`). Marked `// Compositor:`.
- `src/pipeline/overscan.cpp` no longer crashes on the text it prints on the film edge: text is cut at character boundaries (Chinese edge text killed the app), and a data line that ends in a space is allowed. Marked `// Compositor:`.

## Shaders

There is no Metal build phase. When the engine is created it reads every `shaders/*.metalsrc` in the resources folder it was given, puts `spk_common.h` in place of each file's `#include` of it, and compiles each file as its own library (Metal 3.2, safe math, precise functions, as upstream's `build.sh` sets them). A kernel is then looked up in the libraries in turn. So a kernel that doesn't compile fails at run time, when the engine is created, not at build time.

## Building

The pbxproj adds the header search paths (`include`, `src`, `src/core`, `metal-cpp`) and lists each engine `.cpp` with `-O2 -w`. The C ABI reaches Swift through the bridging header. A new `.cpp` needs a line in that list, and a name no other source file in the target has.

## Updating from upstream

1. Copy the new sources and data as above, then apply the patches again, unless upstream has fixed what they fix. Diff the engine against the upstream checkout to see that nothing else differs.
2. Add new `.cpp` files to the pbxproj's flag list.
3. Read the header for changes to the C ABI, and the parameter schema for renamed or new settings: the window's controls and the render plan are keyed by their wire names. Nothing of them is saved in a project.
4. Check what each new data file was made from and under which license. Update `SpektraEngine-commit.txt`, `ThirdPartyNotices.txt` (counts, the list of changes and its date), `Credits.rtf` and the counts in the README and release notes.
5. Run the tests and render with a few stocks: a color negative, a slide, a black-and-white film and a cine negative take different paths.

## Behavior worth knowing

- Input is linear ProPhoto RGB, 32-bit float, by default; the engine drops alpha.
- `output_color_space: "sRGB"` returns sRGB-encoded 16-bit RGBA. Rows are `row_stride_px` apart, which can be wider than the picture.
- With the film edge on, the engine refuses a frame that isn't the gate's shape: crop to it first (`spk_overscan_formats`). The result is larger than the input.
- Black-and-white films print on Ilford Multigrade IV RC, slides are scanned (`scan_film`), motion-picture negatives print on Kodak 2383 or 2393.
- Two things the engine leaves to whoever hosts it, both in `FilmRenderPlan`: the Grain amount is a multiple of the film's own (`film_grain.json`), and a multigrade paper's grade is its filter pack and print exposure (`paper_grade` is the window's setting, not the engine's).
- Portra 400 on Portra Endura prints from a measured table (`minilab/`). It takes no contrast mask, and refuses couplers past 1.5 or film contrast much past 1.3.
