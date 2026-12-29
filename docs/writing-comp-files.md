# Writing Compositor projects (for AI agents and scripts)

A Compositor project (`.comp`) is a folder of PNG layer images plus a `manifest.json`. Anything that can write files can build or edit one, and Compositor updates the open canvas as the files change. No plugin or API is involved.

## Try it

1. Open a project in Compositor 1.3 or later (save a new canvas somewhere, e.g. `~/Desktop/demo.comp`), and keep it open.
2. Ask an AI agent that can edit files on your Mac (Claude Code, Codex and the like):

   > Read docs/writing-comp-files.md in github.com/robbietilton/Compositor, then design a moody night scene in ~/Desktop/demo.comp. Work in steps, one or two layers at a time.

3. Watch the canvas. Each time the agent writes the project, Compositor reloads it, usually within half a second.

What you get are ordinary layers: select them, change their opacity or blend mode, paint on their masks, save.

## The package

```
Example.comp/
├── manifest.json
└── images/
    ├── 6F1D3C2A-0B7E-4E8A-9C4D-2A1B3C4D5E6F.png        a layer's pixels
    └── 6F1D3C2A-0B7E-4E8A-9C4D-2A1B3C4D5E6F.mask.png   its mask (optional)
```

A minimal manifest with one full-canvas image layer:

```json
{
  "format": "com.compositor.project",
  "version": 11,
  "colorSpace": "sRGB",
  "documentID": "0C5E7A91-3B2D-4F6A-8E1C-9D0B7A6F5E4D",
  "width": 1920,
  "height": 1080,
  "resolution": 72,
  "activeLayerID": "6F1D3C2A-0B7E-4E8A-9C4D-2A1B3C4D5E6F",
  "layers": [
    {
      "id": "6F1D3C2A-0B7E-4E8A-9C4D-2A1B3C4D5E6F",
      "name": "Background",
      "imageFile": "6F1D3C2A-0B7E-4E8A-9C4D-2A1B3C4D5E6F.png",
      "isVisible": true,
      "isGroup": false,
      "opacity": 1,
      "blendMode": "Normal",
      "transform": {
        "origin": [0, 0],
        "size": [1920, 1080],
        "rotation": 0,
        "flipX": false,
        "flipY": false,
        "sampling": "High quality"
      }
    }
  ]
}
```

- `layers` runs **bottom to top**: the last layer draws on top.
- Keep `documentID` as it is when editing an existing project.
- Keep `photo` as it is too, if there is one: the imported photo's camera data, which goes into exports.
- `transform` places the layer in document pixels: `origin` is its top-left corner, `size` its width and height, `rotation` is in degrees, clockwise. The image is stretched to `size`, so a layer can be smaller than the canvas (a cut-out placed with `origin`) or scaled.
- `sampling` is `"High quality"`, `"Smooth"` or `"Nearest"`.
- `opacity` runs from 0 to 1.

## Rules that matter

Break one of these and Compositor refuses the whole file **without any message**: the open canvas just stays as it was. If nothing updates, check these first.

- **Image files are named after their layer.** A layer with `"id": "6F1D…"` must use `"imageFile": "6F1D….png"`, and a mask `"maskFile": "6F1D….mask.png"`, with the ID in uppercase as written in the manifest. One ID per layer, unique in the project.
- **Images are 8-bit PNGs** in `images/`. Layer images are RGBA; masks are 8-bit grayscale (white shows the layer, black hides it). Anything else becomes a PNG first: a JPEG, WebP or PSD is converted, and a PDF is rendered a page at a time (the app uses 300 DPI) into one layer per page, page 1 on top, the last in the `layers` array.
- **Blend modes are spelled exactly** as Compositor names them: `Normal`, `Darken`, `Multiply`, `Color Burn`, `Linear Burn`, `Lighten`, `Screen`, `Color Dodge`, `Linear Dodge (Add)`, `Overlay`, `Soft Light`, `Hard Light`, `Vivid Light`, `Linear Light`, `Pin Light`, `Hard Mix`, `Difference`, `Exclusion`, `Subtract`, `Divide`, `Hue`, `Saturation`, `Color`, `Luminosity`.
- **Every layer the manifest names has its image in place**, and the manifest is valid JSON.
- **A line's `lineStyle` and `lineCap` need a manifest `version` of at least 15**, and only a `shape` of kind `Line` may carry them: `lineStyle` is `Solid`, `Dashed`, `Long Dash` or `Dotted`, and `lineCap` is `Square` or `Round`.
- **A rectangle or ellipse's inside stroke needs a manifest `version` of at least 22.** `strokeWidth` is its thickness in document pixels (above 0, at most 5000) and `strokeRed`, `strokeGreen` and `strokeBlue` are 0–1. Leave them out for no stroke. A line cannot carry them.
- **Vertical text needs a manifest `version` of at least 29**: `"vertical": true` in a layer's `text` (see Text layers).

## Writing safely while the project is open

Compositor reads the project as soon as it changes, so never leave it half written:

1. Write any new or changed PNGs into `images/` first.
2. Then write the manifest to a temporary file inside the package (for example `.manifest.json.tmp`) and rename it over `manifest.json`. A rename is atomic: Compositor sees either the old manifest or the new one, never part of one.

To change an existing layer, keep its `id` and overwrite its PNG, then rewrite the manifest. The layer updates in place, in the same spot in the stack.

Remove images you no longer reference once the manifest no longer lists them.

A project Compositor saved also has a `QuickLook` folder (`Preview.jpg`), which Finder shows as its Space-bar preview. When you change a project, delete that folder, so Finder doesn't preview an out-of-date picture; Compositor writes it again the next time it saves.

## What the open app does

- It reloads about a third of a second after writes stop. Several writes in quick succession arrive as one update, so pause briefly between steps if a viewer should see each one.
- A reload keeps the zoom, scroll and selection, but clears undo, as reopening a file does. Snapshots the person made in the History panel stay, so they can go back to the picture as it was before your change.
- If the person has unsaved changes of their own, Compositor asks them to revert to your version or keep theirs, and never replaces their work silently.
- A write that fails to load is ignored until the next change, so a mistake you then fix will still show up.
- Changes are noticed from the manifest's contents and from each image's name and size, not from when files were written. Rewriting a PNG with different pixels changes its size in practice. If you replace an image with one of exactly the same byte size, also make a change to the manifest, such as renaming the layer; writing identical manifest bytes back isn't enough.

## Masks

Add a mask to any layer with `"maskFile": "<id>.mask.png"` and `"maskEnabled": true`. The mask covers the layer's own pixels, so it has the same pixel size as the layer's image. Soft grays give soft edges.

## Text layers

A text layer is an image layer that also says what it is a picture of, so that a double-click opens it for typing. Compositor shows the PNG until then and doesn't draw the text itself, so the PNG has to show the same text, in the same place, 12 pixels in from each side of the layer:

```json
"text": {
  "content": "春眠不觉晓，\n处处闻啼鸟。", "fontName": "PingFangSC-Regular", "fontSize": 72,
  "red": 0.1, "green": 0.1, "blue": 0.1, "alignment": "Left", "tracking": 0, "leading": 0,
  "vertical": true
}
```

- All of these fields but `vertical` have to be there. `fontName` is a PostScript name, `alignment` is `Left`, `Center` or `Right`, and `leading` is the line height in pixels, 0 for 120% of the font size. `boxSize` (`[width, height]`, the layer's whole size in its own pixels) makes the text wrap.
- `"vertical": true` (manifest `version` 29) sets the text in columns, read from top to bottom and following one another from right to left: Chinese, Japanese and Korean stand upright, Latin letters and digits lie on their sides, `Left`, `Center` and `Right` line the columns up at the top, middle and bottom, and `leading` is the width of a column. Leave it out for text in lines; don't raise the version of a project without vertical text.
- If you can't draw the letters the way Compositor will, use the `add_text` tool of the MCP server ([mcp.md](mcp.md)) with `"direction": "vertical"`, which makes the layer in the app.
- More fields (`colorRuns`, `fontRuns`): [project-format.md](project-format.md), Editable text.

## Adjustment layers

An adjustment layer has an `adjustment` object and no `imageFile`, and it affects everything below it. Every kind carries identity `levels` and `curves` blocks, plus its own settings. A warming Curves layer:

```json
{
  "id": "A1B2C3D4-E5F6-4A7B-8C9D-0E1F2A3B4C5D",
  "name": "Warm Grade",
  "isVisible": true,
  "isGroup": false,
  "opacity": 1,
  "blendMode": "Normal",
  "transform": { "origin": [0, 0], "size": [1920, 1080], "rotation": 0, "flipX": false, "flipY": false, "sampling": "High quality" },
  "adjustment": {
    "kind": "Curves",
    "hue": 0, "saturation": 0, "lightness": 0, "colorize": false,
    "levels": { "channel": "RGB", "ranges": [
      { "black": 0, "gamma": 1, "white": 255, "outputBlack": 0, "outputWhite": 255 },
      { "black": 0, "gamma": 1, "white": 255, "outputBlack": 0, "outputWhite": 255 },
      { "black": 0, "gamma": 1, "white": 255, "outputBlack": 0, "outputWhite": 255 },
      { "black": 0, "gamma": 1, "white": 255, "outputBlack": 0, "outputWhite": 255 } ] },
    "curves": { "channel": "RGB", "channels": [
      [ { "x": 0, "y": 0 }, { "x": 255, "y": 255 } ],
      [ { "x": 0, "y": 0 }, { "x": 120, "y": 147 }, { "x": 255, "y": 255 } ],
      [ { "x": 0, "y": 0 }, { "x": 100, "y": 114 }, { "x": 255, "y": 255 } ],
      [ { "x": 0, "y": 0 }, { "x": 115, "y": 97 }, { "x": 255, "y": 238 } ] ] }
  }
}
```

- `ranges` and `channels` run RGB, then red, green, blue. Curve points go in increasing x, the first at x 0 and the last at x 255. With manifest `version` 28 those two may sit further in, and the curve is level past them.
- `kind` is one of `Hue/Saturation`, `Levels`, `Curves`, `Exposure`, `Gradient Map`, `Grain`, `Invert`, `Black & White`, `Color Balance`, `Gaussian Blur`, `Motion Blur`, `Add Noise`, from manifest `version` 16 `Progressive Blur`, `Bloom / Glow` and `RGB Split`, from 18 `Vignette`, `Lens Effects` and `Tonal Contrast`, from 19 `Sharpen`, and from 21 `Reduce Noise`, whose settings go in a `filterLayerSettings` object (fields and ranges in [project-format.md](project-format.md), versions 16, 18, 19, 20 and 21; from 30 Bloom / Glow’s `bloomStyle` may be `Light Sources`, for lamps that shine, best with a `bloomThreshold` of about 70), and from 25 `Color Lookup`, whose `colorLookSettings` name a built-in look or an imported `.cube` table (version 25), from 26 `Liquify`, which warps what’s below it, and from 28 `Camera Raw` (below), and from 35 `Lighting Effects` (below). A Liquify layer’s settings hold found faces, bodies and brush moves made in the app (project-format.md, version 26): keep them as they are.
- For Hue/Saturation, set `hue`, `saturation` and `lightness` on the adjustment itself. Color Balance takes a `colorBalanceSettings` object (`shadowCyanRed`, `shadowMagentaGreen`, `shadowYellowBlue`, and the same for `mid` and `highlight`, each −100 to 100, plus `preserveLuminosity`).
- Camera Raw (manifest `version` 28) grades a whole photo in one layer. Its `cameraRawSettings` name only what should change; the rest stays neutral. All fields and ranges are in [project-format.md](project-format.md), version 28. A bright, slightly warm portrait with a soft vignette:

```json
"adjustment": {
  "kind": "Camera Raw",
  "hue": 0, "saturation": 0, "lightness": 0, "colorize": false,
  "levels": { "channel": "RGB", "ranges": [
    { "black": 0, "gamma": 1, "white": 255, "outputBlack": 0, "outputWhite": 255 },
    { "black": 0, "gamma": 1, "white": 255, "outputBlack": 0, "outputWhite": 255 },
    { "black": 0, "gamma": 1, "white": 255, "outputBlack": 0, "outputWhite": 255 },
    { "black": 0, "gamma": 1, "white": 255, "outputBlack": 0, "outputWhite": 255 } ] },
  "curves": { "channel": "RGB", "channels": [
    [ { "x": 0, "y": 0 }, { "x": 255, "y": 255 } ],
    [ { "x": 0, "y": 0 }, { "x": 255, "y": 255 } ],
    [ { "x": 0, "y": 0 }, { "x": 255, "y": 255 } ],
    [ { "x": 0, "y": 0 }, { "x": 255, "y": 255 } ] ] },
  "cameraRawSettings": {
    "exposure": 0.3, "highlights": -35, "shadows": 20, "temperature": 8, "vibrance": 15,
    "vignetteAmount": -20,
    "curve": { "rgb": [ { "x": 0, "y": 0.02 }, { "x": 0.25, "y": 0.22 }, { "x": 0.75, "y": 0.79 }, { "x": 1, "y": 1 } ] },
    "mixer": { "luminance": [0, 12, 0, 0, 0, 0, 0, 0] },
    "detail": { "sharpenAmount": 40, "sharpenMasking": 50 }
  }
}
```

  It works on everything under it as one picture. To grade one layer alone, put it right above that layer and set its `maskSourceID` to that layer's `id`; to grade a part, give it a mask.
- Lighting Effects (manifest `version` 35) lights everything under it with up to three lamps. Beside the blocks every kind carries, give `lightingSettings` with what should differ from the panel's defaults, lamps at document pixels; leave out `analysisFile` and `place`, and the app reads the picture itself:

```json
"lightingSettings": { "relight": { "lamps": [ { "position": [300, 200], "strength": 70, "color": { "red": 1, "green": 0.8, "blue": 0.56 } } ] } }
```
- For the other kinds, the easiest way to get the exact shape is to add one in Compositor, save, and copy it from that project's manifest.

## More

- Folders, layer effects and everything else the format holds: [project-format.md](project-format.md).
- Limits: canvases up to 30,000 pixels on a side; layers, masks and the grids of Liquify layers count toward memory budgets that scale with the Mac.

## GIF layers

Use version 17 or later and add a `gif` object with `sourceFile: "<id>.gif"` and a zero-based `selectedFrameIndex` to an ordinary image layer. Embed the original GIF under `images/`, and keep `imageFile: "<id>.png"` as the selected frame's unmasked pixels. Save assets before replacing the manifest.

Preserve existing geometry, frame order, edited frames and timing when editing a package; the layer's one mask applies to every frame, so never bake it into frame pixels. See [project-format.md](project-format.md) (version 17) for the fields and limits.
