# Compositor MCP

AI apps that speak the Model Context Protocol (MCP), such as ChatGPT, Claude and Claude Code, can work in Compositor: open and make projects, add layers, text and shapes, paint, adjust, mask, preview, export and save. They work in the editor you see, in its normal undo history.

## Connect

1. In **Compositor → Settings → General**, turn on **Allow MCP control**.
2. Under **Add Compositor to your AI app**:
   - **ChatGPT**: click **Connect**, then quit and reopen ChatGPT. Compositor keeps a copy of ChatGPT's settings as they were, and **Disconnect** takes Compositor back out.
   - **Claude**: click **Connect**, then **Install** in Claude. To remove it, use Claude's Settings › Plugins.
   - **Claude Code**: click **Copy Setup** and paste it into Terminal.
3. Ask your AI app to do something in Compositor.

Each connection starts `compositor-mcp`, a small program inside Compositor.app, so nothing else needs installing. If Compositor moves (into Applications, say), connect again. Claude's extension finds Compositor wherever it is.

If Allow MCP control is off, Compositor asks the first time an AI app tries to use it, and remembers your answer. Turning it off blocks new requests, including from AI apps that are still running.

Compositor runs in macOS's app sandbox, which keeps it out of other apps' files. It makes two narrow exceptions, for these buttons: it can change ChatGPT's settings folder (`~/.codex`) and read Claude's extensions folder and settings file, nothing else. Claude Code needs a command run in Terminal, which the sandbox doesn't allow, so it takes a pasted line.

## How it works

The AI app starts `compositor-mcp` and talks to it over stdin and stdout. For each tool it uses, `compositor-mcp` writes the request to a private folder that only your macOS account can read (`/private/tmp/compositor-mcp-<your user ID>`) and opens it in Compositor, launching it in the background if need be, followed by any file the request brings, such as an image to import. Compositor answers in the same folder. Opening files in Compositor is how a sandboxed app is allowed to read them, so `compositor-mcp` runs outside the sandbox. It reads files it's asked to import or open and writes exports and copies where it's asked. It never replaces an existing file.

There's no network connection, listening port or background service, and nothing runs in Compositor between requests. Projects hold no MCP data. The setting applies to every AI app under your macOS account, so connect only AI apps you trust with your projects.

## Typical workflow

1. Call `list_projects`. Pick the tab to work in and call `select_project` if it isn't active. Use `new_project` for a blank canvas or `open_project` for a saved project.
2. Call `get_project` for the canvas size, layer IDs, layer order and current settings. Most tools take the active project's ID. If someone switches tabs midway, later calls are refused until `select_project`.
3. Import media, add text or shapes, paint, transform layers, change their appearance, or work with masks and selections. `list_commands` and `run_command` reach the editor's Image, Layer, Select, Filter and View menus and its tools. A command that opens a panel or dialog brings Compositor forward for you to finish it. `add_text` takes `"direction": "vertical"` for text in columns from right to left; `x` and `y` are the layer's upper-left corner either way.
4. Call `preview` to see the canvas. Use `undo` and `redo`, `export_png` for a flattened image, or `save_project_copy` for a layered copy. `save_project` saves a project that already has a file. To keep working in a new file, save a copy and open it.

GIFs and videos import as animated layers. GIF frames and timing have their own tools. Movies stay linked to their original files. Use the timeline in the app to play and scrub them.

Compositor refuses edits while another tool or dialog is in use. Some imports, such as Photoshop files with conversion choices, need you in the app. If a call times out, check the project before trying again.

## Unattended RAW import

Omit `raw` from `import_media` to choose settings in the usual Develop sheet. Pass `"raw": {}` to skip the sheet and use the camera’s as-shot settings, or override individual controls. For example, these arguments increase exposure by 0.3 EV and set Boost to 0.95.

```json
{
  "project_id": "b9fa0039-c316-414d-a2ce-dafcb968037a",
  "path": "/Users/me/Photos/DSC_1234.NEF",
  "raw": { "exposure": 0.3, "boost": 0.95 }
}
```

Use your active project ID and a local RAW file. The result is a full-resolution 16-bit layer. Call once per file to process a batch.

| Field | Accepted values |
| --- | --- |
| `exposure` | −3 to 3 EV |
| `temperature` | 2000 to 12000 K |
| `tint` | −150 to 150 |
| `boost`, `noise_reduction` | 0 to 1 |
| `lens_correction`, `highlight_recovery` | `true` or `false` |
| `match_preview` | `true` (the default) brings brightness, contrast and color close to the camera’s own preview in the file; `false` keeps the RAW decoder’s own |

Noise reduction, lens correction, and highlight recovery depend on camera support. An unsupported or invalid field returns an error naming that field. Supplying `raw` for a non-RAW file also fails.

## Portrait retouching

Import the photo, then retouch it. Every part is ordinary layers behind masks, in folders named ✨ Auto Portrait and 💄 Makeup, so an AI app’s result can be refined by hand in the editor or with the other tools here. All settings are optional; what a call leaves out keeps its default.

| Tool | What it does |
| --- | --- |
| `portrait_body` | Reshapes the body: `waist`, `shoulders`, `arms`, `legs`, `legLength`, `headSize`, each −100 to 100 (positive is slimmer, longer or smaller). It moves the photo’s pixels, so do it first. |
| `portrait_auto` | The one-click retouch: skin smoothing, blemishes, even tone, glow, eyes, teeth, lips, the body's visible skin (gentler than the face, clothes left alone), and optionally brows, contouring, catch lights, a soft relight, de-shine, pores, wrinkles and a skin tone shift (fairer or more tanned, warmer or cooler, on the face and the body's skin). Needs a face. |
| `portrait_makeup` | A `look` (Nude, Peach, Rose, Retro Red, Warm Brown, Smoky) and changes to any item: lipstick, blush, shadow, liner, brows, lenses, hair, aegyo (the fullness under the eyes). |
| `apply_portrait_recipe` | Body, face shape, auto portrait, makeup, background blur, color looks, then a Camera Raw grade, from a recipe named in `list_portrait_recipes` or passed as an object. `people` (`women`, `men` or `children`) says who everyone in the photo is, for a recipe with versions: say it only when the person has told you. |
| `list_portrait_recipes`, `get_portrait_recipe`, `save_portrait_recipe` | Read and keep recipes. A built-in recipe’s name can’t be reused. |

```json
{
  "project_id": "b9fa0039-c316-414d-a2ce-dafcb968037a",
  "settings": { "strength": 70, "style": "Refined", "parts": { "dimension": true } }
}
```

A recipe is plain JSON, shared as a file from the Recipes page of the Portrait Retouch panel as well:

```json
{
  "name": "Soft Rose",
  "auto": { "strength": 60, "style": "Natural" },
  "makeup": { "look": "Rose", "items": { "lipstick": { "color": "#C85A6E", "amount": 60 }, "hair": { "on": true, "color": "#6B3F2A" } } },
  "body": { "waist": 20, "legLength": 25 },
  "faceShape": { "eyeSize": 15, "jawline": 20 },
  "blur": { "amount": 40, "byDistance": true },
  "looks": { "person": { "look": "Creamy Skin", "amount": 70, "skinProtection": 60 }, "background": { "look": "Muted Gray", "amount": 50 } },
  "cameraRaw": { "settings": { "exposure": 0.2, "highlights": -30, "vibrance": 15 }, "opacity": 100 },
  "variants": {
    "men": { "amounts": { "smoothing": 60, "lips": 30 }, "makeup": 0, "faceShape": 50, "body": 50 },
    "children": { "amounts": { "smoothing": 30, "pores": 0 }, "makeup": 0, "faceShape": 0, "body": 0 }
  }
}
```

Every part but the name may be left out, and a part left out isn't touched. `faceShape` holds Face-Aware Liquify’s sliders, each −100 to 100, the same for every face. `looks` takes the app’s own color looks by their English names; an imported table can’t be kept in a recipe. `cameraRaw` is a Camera Raw grade over the whole picture, put on as a Camera Raw layer above the retouch: `settings` are the panel’s sliders by the names a project file uses, all but Geometry and Skin Tone (`skinTone`), which is for the people in one photo, each at its default when left out; `opacity` (0 to 100), `blend` (a blend mode’s name) and `underLooks` (true to have the color looks over it) are the layer’s own. `variants` are the recipe’s versions for women, men and children, in percent of its own amounts: what one doesn’t name is as the recipe has it, except that men and children wear no makeup unless `makeup` says so, and a version left out altogether is the lighter one the app starts from. They are used only for people someone has said are women, men or children, face by face in the panel (Who Is Who), photo by photo in Batch, or for a whole photo with `people` here. Nobody’s age or sex is guessed.

To retouch several photos from an AI app, make a project for each (`new_project` at the photo’s size), then `import_media`, `apply_portrait_recipe` and `export_png`. In the app, use Batch on the Recipes page, which retouches the files you choose into a folder of new copies, as JPEG, PNG or by one of the export presets. Originals are never changed. A photo with no face, or no body for a recipe that reshapes one, is reported and skipped.

A recipe either goes on whole or not at all: if a part can't be done (no face for the Auto Portrait, say), what the call had already done is undone and the error says why. Applying the same recipe again replaces its Auto Portrait, makeup, blur, looks and Camera Raw grade, and leaves the body and faces as the first time reshaped them; a different body setting adds to what's there, so undo first (a recipe with a `faceShape` starts again from the photo as it was before the last).
