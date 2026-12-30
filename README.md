<p align="left"><img src="docs/images/readme-icon.png" width="108" alt="Compositor icon"></p>

# Compositor

Adobe Photoshop costs too much and tools like GIMP don’t feel familiar enough for me to stay in flow. That’s why I built Compositor.

The goal was to create a full-featured image editor that is completely free and open source. I used to use Photoshop for compositing and post-processing, so Compositor is built around that workflow - with the tools needed to create a pixel-perfect final image.

Because it’s open source, you can download the Xcode project and add, remove, or modify any feature to fit your workflow.

![Compositor editing a photo, with its tools on the left and the Layers panel on the right](docs/images/compositor.webp)

## Installation

### Download
Get Compositor from [robbietilton.com/compositor](https://robbietilton.com/compositor), or download the latest release directly from [GitHub Releases](https://github.com/robbietilton/Compositor/releases/latest).

### Homebrew

```sh
brew install --cask robbietilton-compositor
```

## Automation

AI apps that speak MCP, such as ChatGPT, Claude and Claude Code, can work in Compositor: turn on **Allow MCP control** in Settings and connect your app from there. See [docs/mcp.md](docs/mcp.md).

## Features

### Layers
- Layers and folders, with opacity and Photoshop's full set of blend modes in its order — a folder's opacity dims everything inside it
- Layer masks: paint, fill, invert, blur and feather them anywhere on the canvas, past the layer's own pixels; link or unlink them to transform a mask on its own
- Clipping masks and folder masks
- Adjustment layers: Hue/Saturation, Levels, Curves, Exposure, Gradient Map, Grain, Black & White, Color Balance, Invert, and filter layers: Gaussian Blur, Motion Blur, Progressive Blur, Sharpen, Reduce Noise, Noise, Vignette, Bloom / Glow, RGB Split, Lens Effects and Tonal Contrast
- Layer effects: Stroke, Drop Shadow, Color Overlay, Inner Shadow, Outer Glow, Inner Glow and Fill (fades the layer's pixels and keeps its effects, so a layer can be just its stroke), rendered on the GPU and editable at any time
- Merge Down, Merge Layers and Merge Group (⌘E)
- Stamp Visible (Layer menu, ⌥⇧⌘E), Photoshop's: everything that shows as one new layer on top, the layers it came from all kept — one layer of the whole picture to liquify or transform after a stack of retouching. Hidden layers stay out of it. It is put together in the background, so the window keeps answering. The stamp is named 📸 Stamp, and the portrait retouch takes it for a photo of its own: a retouch run on it is laid above it, the one underneath left as it was, and Hold to Compare leaves the stamp out too
- Stamp Visible, Merge and Export work out each layer and adjustment behind a mask only where the mask lets anything through, so a portrait's retouch of a lip or an eye costs that much and no more: a 24 MP photo with a full one-click retouch stamps in under half a second, a 16-bit one in under a second, the same pixels as before
- Duplicate, rename inline, reorder and nest by drag and drop; Option-drag to duplicate; a right-click menu in the Layers panel
- Copy and paste whole layers and folders (⌘C/⌘V with no selection), within a project or between projects, or drag them between projects

### Transform
- Non-destructive move, scale, rotate and flip — images keep their full resolution however small you make them
- Free distort (⌘-drag a handle), with Shift to lock to an axis
- Warp a single image layer, or the selected pixels (⌘T with a selection, or Layer › Warp Selection), with the curved grid icon immediately to the right of Align in the Move tool’s bar. Drag squares to reshape the grid, drag round handles to bend edges, and Option-click a square to pin or release it. Apply resamples the layer and its linked mask.
- Puppet Warp (Layer › Puppet Warp, or the pin button in the warp's bar): click to place pins on the layer or the selected pixels and drag one; the picture round it follows, turning rather than stretching, while the other pins hold their places. Option-click a pin to remove it.
- With pixels selected the Move tool works on them, as Photoshop's does: its box goes round the selection, a drag (or an arrow key) moves the selected pixels, Option-drag a copy of them, and a drag of a handle lifts them to scale, rotate or distort as ⌘T does. Deselect (⌘D) to move the whole layer; live text, shapes, movies and animations always move whole
- Transform several layers, or a whole folder, together
- Snapping to canvas and layer edges and centers, with guides
- Distances (View › Show › Distances): pixel gaps to the canvas edges and nearby layers while moving a layer, and to the layer under the pointer with ⌘ held
- Exact values for position, size, scale and angle, stepped with the arrow keys
- Flip Layer and Flip Canvas, horizontal and vertical
- Align and Distribute layers to each other, the selection or the canvas, from the Move tool's bar or the Layer menu

### Selections
- Rectangle and Ellipse Marquee, Freehand and Polygonal Lasso, and the Magic tool — Wand selects by color, Object traces whatever you click (Tab switches)
- Select Subject, or the Skin, Hair or Lips of everyone in the picture, and Expand, Contract and Feather on any selection
- Select and Mask (Select menu, ⌥⌘R) refines the edge of any mask or selection down to strands of hair, over black, white, a checkerboard, red or the layers beneath, and Decontaminate Colors takes the old background's color out of it, onto a new layer
- Add to and subtract from selections, move the outline, or move and duplicate the pixels inside
- Load a layer's pixels or a mask as a selection
- Content-Aware Fill, which can also extend an image past its edges

### Painting and retouching
- Brush with size, hardness, opacity and smoothing, in Paint or Erase mode (B and E), and Shift for straight lines. Dragging with Control and Option held, or with the right button, resizes any brush on the canvas; with Shift it sets the hardness
- Four brushes: Airbrush (soft, with hardness), Pen (smooth ink that tapers at its ends), Pencil (graphite on the paper's grain, building up as you go over it) and the Light Brush (dodge and burn in color). It reads the visible tones on the selected layer and below it as you paint. Try a blank Normal layer above a photo to keep the strokes separate. On transparency, it paints a glow or shadow. Middle gray is neutral. Press D for black and white and X to swap.
- Pen pressure for the Brush's size and opacity, on a graphics tablet; the Pen and Pencil follow it on their own
- Spot Healing Brush (content-aware), on the layer itself or sampling all layers, so the healing can sit on an empty layer above the photo
- Clone Stamp, aligned or not, sampling one layer or all of them
- Blur tool, on pixels or masks, with Smudge and Liquify, Photoshop's tools: Push, Reconstruct, Smooth, Twirl Clockwise and Counterclockwise, Pucker, Bloat, Push Left, and Freeze and Thaw Mask, painted in red. Liquify keeps what it has moved on a layer across strokes, so Reconstruct and Restore All put any of it back and Show Mesh draws it, out to the canvas's edges; a selection freezes everything outside it, and a pen's pressure can set the strength
- Gradient tool and Shape tool (rectangles, rounded rectangles, ellipses and lines), which stay editable rather than being rasterized
- Type tool (T): inline multiline editing in draggable, resizable paragraph boxes; font, size, color, direction (lines, or columns from right to left), alignment and spacing in the tool header; transform text and use it as a clipping mask
- Eyedropper and a full color picker

### Portrait retouching
- The Portrait Retouch panel (Retouch menu) sets up a retouch in one click, as ordinary layers to go on working on: frequency separation (Linear Light, rebuilding the photo to within a level, 16-bit for a 16-bit photo), skin smoothing that takes out spots, red marks and blotches and keeps pores, hair, freckles and moles, behind a black mask to brush in, its strength and other settings still adjustable once it is made, a neutral gray layer for dodge and burn, dual curves, and hidden black-and-white and color inspection views tuned to the face. Everyday and Studio presets; radii sized from the face Vision finds
- Auto Portrait (the panel's Auto page): one click finds each face, small ones in a full-length shot too, and adds a folder of layers, each behind its own mask: skin smoothing that leaves beards alone, blemish removal that leaves moles and freckles, even tone, glow, eye whites, irises, under-eyes, teeth and lips, the skin of the ears, neck, arms and legs more gently and without the clothes, and optionally brows, contouring, catch lights, a soft relight, de-shine, pores and wrinkles. One strength slider that needs no recalculation, three styles, and smoothing held back before the skin loses its texture. Each face in a group photo is worked on at its own size
- A retouch stays on its photo when the photo is moved, turned, cropped or resized, and the panel, opened again, shows the amounts it was made with
- The Pro page tunes each of those layers on its own, as you drag: its amount and its own settings, with a brush button for painting its mask
- Makeup: six looks, and lipstick (matte, satin or gloss), blush, eye shadow, eyeliner, brow tint, colored lenses and hair color, each a color layer behind its own mask that keeps the skin's own texture
- Recipes keep a whole look (body and face shape, Auto Portrait, makeup, background blur, color looks, a Camera Raw grade) as a JSON file to apply again, with lighter versions for men and children where you say who is who, and Batch retouches a set of photos with one into new files, a few at once where memory allows, as JPEG, PNG or by an export preset, noting shut eyes, soft focus and blown highlights
- One-click brush set-ups for dodge and burn, skin smoothing and the dual curves, and Liquify's tools, which have a button of their own in the tool rail and lay out in the options bar
- Face-Aware Liquify (Filter menu, beside Liquify, and in Liquify's options bar): Vision finds each face, outlined over the picture as Photoshop's are and following the sliders, a click on one choosing it; and sixteen sliders, Photoshop's, reshape its eyes, nose, mouth and face shape without a brush. Sized from the face's own landmarks, so they fit a face of any size turned any way; each face has its own settings; 16-bit and HDR layers are reshaped at their own depth; with a selection, what's outside it holds still
- Body Liquify (Filter menu, and the panel's Tools page): Vision finds the body's joints, and six sliders slim the waist, shoulders, arms and legs, lengthen the legs and shrink the head, without a brush
- Face-Aware Liquify has presets (Slim Face, V Face, Big Eyes, Smile and more) as starting points, and the eye sliders can move both eyes or the left or right one alone
- Update, on the Auto and Makeup pages, finds the faces again, adds the parts switched on since and leaves the masks you painted alone (a part switched off is hidden, not removed); Rebuild from Scratch starts over. In a group photo each face has its own slider for how much of the retouch it takes
- Skin Tone (Auto page) makes the face's and the body's skin fairer or more tanned, warmer or cooler; Aegyo-sal (Makeup page) adds the fullness under the eyes
- Background Blur (Filter menu, and the panel's Tools page) keeps the person sharp and blurs what's behind them, more the farther it lies when the depth model is on hand, as a layer with a mask to paint
- Remove Stray Hairs (Filter menu) clears flyaway strands round the head onto a new layer with a mask to paint; it works best on plain and blurred backgrounds, and does less on busy ones
- Hold to Compare (the button under the photo, or the \ key held over the canvas) shows the photo without its adjustment and retouch layers (Curves, Camera Raw, Color Lookup and the rest; text, shapes and other pictures stay) for as long as it is held, changing nothing in the project
- Layers are named as the compositor-retouch skill names its own, by the emoji they begin with, so each recognizes what the other made

### AI
- The AI panel (Retouch menu) removes objects, fills a selection from a description, replaces the background (the subject found by Vision) and grows the canvas, through a service set up in Settings › AI: an OpenAI-compatible endpoint, Google Gemini, ComfyUI on your Mac or network with your own workflows, Stability AI, Replicate or fal. Keys stay in the keychain, and only the area being edited is sent, when you click Generate
- Results go in as a new layer whose mask shows them only where they belong; up to four results to choose between

### Adjustments and filters
- Camera Raw filter: light, color, curves, color mixer, color grading, detail, optics and geometry, in a panel beside the canvas; each section resets to its defaults from its header
- Point Color, in Camera Raw's color mixer: click up to eight colors in the photo to change each and the colors near it. Uniformity brings those together, evening out ruddy cheeks, ears and necks while their light and shade stay
- Skin Tone, in Camera Raw's Color section: one click finds the skin and its own color, masks a Camera Raw layer to it and draws reddish, yellowish and pale skin together, face and body, with one slider for how far. Light and shade stay. In a group everyone goes in that one layer, each toward a color of their own: one slider for all, and each can have another amount or color, or be left out
- Camera Raw layers: the whole Camera Raw panel except Geometry as an adjustment layer. Double-click to change it at any time; it works with masks, clipping, opacity, 16-bit and HDR. Apply as Layer, in the Camera Raw filter, puts the settings in a layer above the photo instead of changing its pixels
- Camera Raw layer masks: linear and radial gradients with handles on the canvas, Subject, Person, Background, the Skin, Hair, Beard, Glasses, Lips or Eyes of the people in the picture (in color or black and white, small in a group, hands alone and heads from behind too; those far back and out of focus may be left out), Luminance Range and Color Range, added to, subtracted from or intersected with one another, and changed again later from the panel. In a picture of several people, a mask of them or of a part of them can be kept to one, chosen by their head in the panel. Show Mask lays red over the canvas where the layer applies; Update makes a mask again when the picture underneath has changed. Clothes masks what the people wear, without skin, hair, bags and jewelry; it needs a model of 16 MB that Settings › AI downloads when you click its Download button, and never by itself
- Camera Raw presets: seven built in, and your own, saved with the sections you choose, turned up or down with Amount, and imported and exported as JSON files; on the filter and on Camera Raw layers
- Auto in Camera Raw sets exposure, contrast, highlights, shadows, whites, blacks, vibrance and saturation from the picture, or from the selection
- Camera Raw before and after: a split with a divider to drag on the canvas, or hold `\`
- Lens profiles in Camera Raw's Optics: distortion, vignetting and fringing corrected from the measurements of 1,481 lenses, the photo's own found from its metadata or picked from the list
- Curves, in Camera Raw and in the Curves filter and layer: drag the black and white points sideways, type a point's Input and Output, nudge it with the arrow keys (Shift for ten), remove it with Delete or by dragging it off the graph. Camera Raw's Targeted Adjustment adds a point for the tone pressed on the picture
- Levels (with Auto), Curves, Hue/Saturation, Exposure, Gradient Map, Grain, Black & White, Color Balance and Invert
- Color Lookup, as an adjustment layer or from the Image menu: twenty-three looks graded in a perceptual color space, in four families (skin tone, cinema, camera styles, black and white), each shown on the picture it would change, with a strength and a skin protection that keeps faces their own color under the look's cast; or any .cube table from Photoshop, Lightroom or DaVinci Resolve, kept in the project. The film family of earlier versions is no longer offered, Film Simulation having taken its place; a project that uses one of those looks still opens and looks as it did. The Portrait Retouch panel's Looks page puts one look on the person and another on the background, each a Color Lookup layer behind its own mask, found by Vision and pulled onto the hair
- Match Color (Image menu) gives a layer the light and color of the layer beneath, another layer, an open project or a picture, for a person on a new background or a set of photos; the result is a clipped Color Lookup layer, still editable
- Scopes as DaVinci Resolve has them: a histogram, a waveform (brightness across the picture), an RGB parade (each color across it) and a vectorscope (hue and saturation, in Rec. 709's Cb and Cr, up to four times closer in on skin's quiet colors), with a line along the hue of skin that can be hidden. In Camera Raw, one at a time over the sliders; in View › Histogram and Scopes, up to all four in a resizable window that follows every change on the canvas live while the whole picture is in view, and a moment after it otherwise. Either counts the whole picture or only the skin, the mask or the selection, and marks the color under the pointer, in the window as averaged over a few pixels of a large picture. The window also lays a reference over them, a photo from a file or the picture as it is now, to match colors by; it's kept until you remove it or quit
- Curves shows the layer's histogram behind the curve, between input and output ramps; Levels dims the tones its black and white points clip; Camera Raw's histogram draws red, green and blue as three lines over one another, as Capture One's does
- Gaussian Blur and Motion Blur that spread past a layer's edges
- Sharpen, Reduce Noise, Add Noise, Vignette, Bloom / Glow (soft, or the lamps in the picture shining, each in its own color), Diffusion Filter (black mist, white mist, glimmerglass and CineBloom, as Film Simulation's camera has them, on their own), Dither, Scanlines, Pixelate, RGB Split, Lens Effects (anamorphic flare, starburst, mist, prism and bokeh in round, hexagon, oval or cat's-eye shapes), Tonal Contrast, Volumetric Light (fog that thickens with distance around the subject, lit by a light you place, with the photo's own lights glowing into it and optional beams), Rim Light (up to three colored lights behind the subject, with glow that wraps it into the light), Light Wrap (the light of the layers beneath a cut-out, spilling onto its edges so it stands in its new background), Lighting Effects (a lamp placed anywhere in the picture and dragged on the canvas, standing in front of it and falling off with distance, its shape taken from the photo's depth and rounded at the subject's edges and faces: what faces it brightens, what turns away darkens, and a second lamp lights the first one's shade as a fill light does, live as the lights and the sliders move; shadows cast by what stands out, a sheen and a warm edge on skin, catch lights in open eyes that have none, shade given back in the colors round the subject, and the photo's own broad light evened out first; Detailed Shape takes the shape from MoGe-2's normals, a model of about 190 MB downloaded the first time it's turned on), Lens Correction and Remove Background
- Live previews, limited to the selection when there is one
- Undo and redo inside a filter's or Hue/Saturation's panel, for its settings, apart from the document's history
- Last Filter (⌃⌘F) runs the last filter again with the same settings
- A filter opens with the settings last used, in whichever tab that was; Camera Raw opens at its defaults, since what it applied before is in the pixels, or with the grade you just undid. Last Applied, under Reuse Settings in its panel, puts back what was last applied in this document, and Previous Settings what was last applied to another photo, without the crop, geometry and Skin Tone

### Film simulation
- Film Simulation (Filter menu) opens its own window, on the active layer or on a camera RAW file, and works the picture out as a photograph on film: developed to a negative on a chosen stock, then printed on a chosen paper, from each material's measured curves and dyes rather than a color table. The preview follows the settings, and holding a button shows the original
- 121 film stocks, color negative, slide, motion picture and black and white, from Kodak, Fujifilm, Ilford and CineStill, and nine print papers and print films; slides are scanned, not printed
- Exposure and lens color filters; the printing (print exposure, yellow and magenta filtration, preflash, a contrast mask); grain, halation and couplers; film size; a diffusion filter, lens blur and aberrations, light leaks and a date imprint; or, in place of the paper print, the negative read as a digital intermediate
- A RAW file is read as linear light, so its whole latitude reaches the film
- The film's own edge, sprocket holes and lettering, can be drawn round the frame, which crops the picture to the shape of the gauge's frame
- The result goes into the document as a new layer, one undo step: over the layer it was made from, with that layer's opacity, blend mode and mask, and only inside the selection when there is one

### Canvas and files
- Multiple projects in tabs
- A History panel (View › History): click any of the last 100 steps to go straight to it, and keep the states worth coming back to as snapshots for as long as the document is open
- Search Commands (⌘F): find every menu command and tool by name, as in Raycast or Obsidian, and run it with Return
- Toggle Fullscreen (F): the canvas alone on black over the whole screen, with every panel put away; F or Esc brings them back
- Rulers (⌘R), guides dragged from them, a layout grid with adjustable spacing and subdivisions, and Snap To for guides, grid, layers and document bounds
- Choose Perspective in the Crop ratio menu and drag the four corners to straighten a document or photo taken at an angle
- Crop with snapping, the common ratios or your own, a typed width and height, an output size the crop is resampled to, and Option for symmetric cropping; with a selection, the crop starts at it
- Straighten in the Crop tool: drag along the horizon or a wall, or type an angle; the frame stays clear of empty corners, and every layer, mask and text turns whole, without losing detail
- Canvas Size, Image Size and Trim
- What an adjustment layer has a place for, such as Progressive Blur's line or a light, follows the picture through a crop, a new size, a turn or a flip
- The tool bar moves into two columns when the window is too short for one
- A Navigator minimap in the canvas's corner from 300% zoom: the whole document in small with a box around the view; click or drag to move there (View › Navigator)
- Sharp high-quality downsampling when zoomed out, and a pixel grid when zoomed in
- Open (⌘O) takes projects and photos together, each in a tab of its own
- Autosave: unsaved work is copied to a folder of its own every few minutes (Settings › General) and offered back after a crash, each by its picture; a project's own file changes only when you save
- The projects and photos you opened before, as pictures to click, when the app opens (or File › Open Recent › Browse Recent Files)
- Import JPEG, PNG, HEIC, TIFF, WebP, SVG, PDF (every page its own layer, at 300 DPI or fitted to the canvas), animated GIF (one layer whose frames show in a strip under the canvas, to play, paint on, duplicate, delete and retime), camera RAW (with a develop step first; several opened together can share one photo’s settings) and Photoshop PSD and PSB (8-bit RGB; not CMYK). Each Photoshop artboard opens in a tab of its own; folders, masks, blend modes, layer effects (stroke, shadows, glows, color overlay and Fill), fill rectangles/ellipses, and simple text stay editable, vertical text where Compositor draws it as the file shows it; other vectors and text become pixels. A conversion report is shown before anything is applied.
- Large documents: the memory budget scales with your Mac, and a Photoshop file too big to open has its layers cropped to the canvas instead
- A warning as soon as a project passes the megapixels it can hold, not when you save it
- Export PNG (⇧⌘E) and Export As (⇧⌥⌘S, or ⇧⌥⌘W) for PNG, JPEG, WebP (lossy, or lossless at 100% quality), a one-page PDF at the print size or, with a GIF layer, an animated GIF, scaled if you like, with a live preview, JPEG quality and file size; Channel Pack in Export As packs layers into a PNG's red, green, blue and alpha for game textures, and RGB Split's Split to Layers turns a layer back into those four; right-click layers in the Layers panel to export each as its own PNG, trimmed to its pixels; Copy Merged
- Export presets: tick several formats and sizes (long edge, short edge, percent, with a suffix) and write them all to a folder in one go; Export Again repeats that for the next photo without the dialog
- A watermark on exports, text or a picture of your own: its size, opacity, one of nine positions and a margin, or tiled at an angle; it goes into the file only, and presets keep it
- Limit a JPEG's or WebP's file size: the highest quality that fits is found, and the picture is made smaller too if you allow it
- The camera, lens, exposure, date, author, copyright and keywords of an imported photo stay with the project and go into its JPEG, HEIC, TIFF, PNG and WebP exports; where it was taken only when you ask
- Photoshop files keep Levels, Curves, Hue/Saturation, Exposure, Black & White, Color Balance, Invert and two-color Gradient Map layers editable, both ways, Curves with their ends moved in among them
- Keep working while a project saves
- Photoshop-style keyboard shortcuts throughout, and one of your own for any menu command, in Edit > Keyboard Shortcuts
- Drag a number's label to scrub its value, as in Photoshop
- Automatic updates, signed and notarized

### Works with AI agents
- AI agents and scripts can build and edit projects directly: a `.comp` is a folder of PNG layers and a manifest, and an open project updates live as it's written. See [Writing Compositor projects](docs/writing-comp-files.md)

## Requirements

- macOS 26.0 or later on a Mac with Apple silicon
- Xcode 26 or later (to build from source)

## Translations

Compositor is in English and Simplified Chinese. It follows the system's language, or the one chosen in Settings › General › Language. The Chinese is in `Compositor/Resources/zh-Hans.lproj/Localizable.strings`, keyed by the English text; text held in a `String` is written with `String(localized:)`, and names that are also identifiers (an enum's raw value saved in projects) are shown through `.localized` (see `UI/Localization.swift`).

## Other platforms

Compositor is macOS only. These unofficial ports are made by others, not reviewed or supported by me, so please report issues to them:

- [CompositorWindows](https://github.com/Cengokill/CompositorWindows) by [@Cengokill](https://github.com/Cengokill): Windows
- [Composa](https://github.com/dvdstelt/Composa) by [@dvdstelt](https://github.com/dvdstelt): Windows and Linux
- [CompositorLX](https://github.com/ClaudiuJitea/compositorLX) by [@ClaudiuJitea](https://github.com/ClaudiuJitea): Linux

More are listed in [#23 (Windows)](https://github.com/robbietilton/Compositor/issues/23) and [#19 (Linux)](https://github.com/robbietilton/Compositor/issues/19).

## Building

Open `Compositor.xcodeproj` and run the **Compositor** scheme.

## Releasing

`scripts/release.sh` builds a Release version, signs it with Developer ID, notarizes and staples it, and packages it into `dist/Compositor-<version>.dmg`.

It needs, all kept outside this repository:

- a **Developer ID Application** certificate in the login keychain
- notarization credentials saved with `xcrun notarytool store-credentials "compositor-notary" …`
- [`create-dmg`](https://github.com/create-dmg/create-dmg) (`brew install create-dmg`)

## License

Compositor's own code is MIT — see [LICENSE](LICENSE). The film simulation engine is under the GNU GPL, so a build of this repository that includes it is distributed as a whole under [GPL-3.0-or-later](LICENSE-GPL-3.0.txt). The downloads under Installation are upstream's and don't include it. [NOTICE.md](NOTICE.md) says what is under which license.

Film simulation's engine is derived from [spektrafilm](https://github.com/andreavolpato/spektrafilm) by Andrea Volpato, and is the engine of the [SpektraLab](https://github.com/JamesQiu2005/SpektraLab) project, of which this is an unofficial use. spektrafilm's film profiles are licensed CC BY-SA 4.0. Film names are their owners' trademarks. See [docs/film-simulation.md](docs/film-simulation.md).

Volumetric Light's depth model, DepthMini, is distilled from [Depth Anything V2 Small](https://github.com/DepthAnything/Depth-Anything-V2)
(Apache-2.0) and starts from torchvision's ImageNet-trained MobileNetV3 weights (BSD-3-Clause). It isn't in the app:
it's downloaded the first time Volumetric Light opens.

The model that finds clothes for Camera Raw's masks is Google's MediaPipe Selfie Multiclass (Apache-2.0), as
[doctored-models](https://github.com/kpgalligan/doctored-models) publishes it for Core ML. It isn't in the app: only the
Download button in Settings › AI fetches it.
