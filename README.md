# PixelBone

PixelBone is a 2D skeletal animation extension for **Aseprite** (written in Lua). It stores a hierarchical rig in the sprite, generates a capsule skin or binds painted artwork to bones, supports a non-destructive **Rest → Assemble → Animate** workflow, IK, onion skinning, and can import 3D skeletal animations from `.glb` files.

> Current version: **0.9.9**. The rig is stored in `sprite.data.pixrig`; your original layers, Paint Sheets and animation data are not overwritten by binding.

## Features

- Draw, edit, link and delete bones; mirror mode and a humanoid template.
- Per-joint bone radii with a capsule skin preview and optional pixel outline.
- Layered editable **Paint Sheet** artwork with automatic bone binding and explicit per-bone accessory layers.
- **Assembly Pose**: position separated body parts once, without creating animation keyframes.
- Frame-by-frame FK animation with timeline keys, linear/step interpolation, copy/paste pose, onion skin and multiple clips.
- Blender-style IK with 1–8 bone chains, controllers, influence and bend flipping.
- Import 3D skeletal animations (GLB, e.g. Mixamo via Blender) and retarget them to the 2D rig from a chosen camera angle.
- Export the skin or the full animation as layered Aseprite layers.
- Undo/Redo, autosave into the `.aseprite` file, pan and zoom.

## Requirements

- **Aseprite 1.3-rc4-dev** or compatible newer version.
- A sprite in **RGB color mode** for exporting generated layers.

## Installation

1. Back up your `.aseprite` project.
2. Download `pixelbone-0.9.9.aseprite-extension` from the [Releases](../../releases) page (or build it from source, see below).
3. In Aseprite open **Edit → Preferences → Extensions → Add Extension...** and choose the downloaded file. If an older PixelBone version is installed, uninstall it first.
4. Restart Aseprite if needed.
5. Open your sprite and run **File → Scripts → PixelBone 0.9.9...**

## Quick start

The workflow has three modes, shown at the top of the workspace:

1. **Rest** — create and edit bones, radii, groups and the Paint Sheet. Original artwork stays where it was drawn.
2. **Assemble** (`Build` on small windows) — use **Move** / **Rotate** to put separated parts together. These placements are stored as assembly offsets and **do not create keyframes**.
3. **Animate** (`Anim` on small windows) — animate the assembled character. Keys start on frame 1; there is no hidden setup frame.

### 1. Build a rig (Rest)

- Open the **Rig** tab. On an empty rig you can click **Create humanoid skeleton**, or enable **Mirror** to build symmetric limbs automatically.
- Open the **Bone** tab and choose **Draw bone**. Drag on the canvas to create a bone.
  - Start on another bone's **tip** to create a connected child.
  - Start on a bone's **body** (or hold **Shift**) to create a disconnected bone or a new root.
- Use **Link** to drag one bone onto another; release on the parent's tip to connect them, or on its body to keep them disconnected.
- Use **Edit** to drag heads/tails/bodies, **Delete** to remove a bone, and **Select** to inspect a bone without changing it.
- Use **Radius** to change the skin thickness at a joint: drag the joint or the edge of its radius ring **outward** to thicken and **inward** (including past the center) to thin. With **Snap to pixels** enabled, radius steps are rounded to 0.5.
- In **Rest**, a connected child's head follows the parent's tail, and they share the same joint radius.

### 2. Skin groups and artwork

- **Groups** tab: create skin groups, rename them, pick their color, and assign the selected bone (or its subtree) to the active group. Helper bones (group 0) do not render skin.
- **Paint** tab:
  1. Click **Generate new Paint Sheet**.
  2. Click **Open Paint Sheet in Aseprite** and paint/color the separated parts in Aseprite's normal editor.
  3. Click **Refresh artwork** to rebuild the preview and binding.
- The Paint Sheet is read from its **first frame** and remains editable; changing artwork does not rewrite your animation keys.
- For a hat, weapon or other accessory, select a bone and click **New layer for selected bone...**. The whole layer is bound to that bone regardless of pixel distance.
- **Binding+** (optional) adds surface-distance binding, smoothing, gap filling and a **Lock geom.** option to freeze binding geometry against later Rest edits.
- In addition to the Paint Sheet, PixelBone can render the capsule skin itself (enable **Caps** in the toolbar or **Show Capsules** in **More**).

### 3. Assemble the character

1. Switch to **Assemble**.
2. Use **Move** to drag a bone (its children follow), or **Rotate** to turn it. **Shift** + **Move** moves the whole character.
3. In **Bone → Bone Inspector** you can inspect a bone's parent/children/connection, change its parent, reset its assembly placement, or reset all assembly offsets from the **Animation** tab.

Assembly changes affect every animation frame and never add keys.

### 4. Animate

1. Switch to **Animate**.
2. Select a bone on the canvas or in the timeline.
3. Use **Rotate** to rotate it or **Move** to add an offset; a key is written on the current frame.
4. Use the timeline toolbar: **Play/Stop**, frame stepping, **+Key** / **-Key**, **Copy** / **Paste** pose.
5. Click a frame cell to jump to it; double-click a timeline cell to toggle a key.
6. In the **Animation** tab set the animation name, **Frames**, **FPS**, **Step interpolation**, and angle snapping. Create multiple clips with **New animation** / **Animation < / >**.

### 5. IK (optional)

- IK chains use **connected** bones in **Rest**; select a hand/foot bone (the chain tip) and set **IK chain (1..8)** in the **Bone** tab. Chain length counts from the tip, e.g. 2 = thigh + shin.
- **IK** tool: drag the ring on a hand or foot. If the chain has a controller, dragging moves the controller; otherwise the limb bends directly.
- Use **Add controller to selection** to create a helper controller bone, adjust **IK influence %**, toggle **IK enabled**, or use **Flip bend** to switch the bend side. **Delete IK** removes the chain.

### 6. Import 3D animation (GLB)

1. Open the **Animation** tab and click **Import 3D animation (GLB)...**.
2. Choose a `.glb` file (for example Mixamo exported through Blender), pick the clip, frame range and FPS.
3. Adjust the camera preview with **Yaw**, **Pitch**, **Roll**, **Flip** and **Scale**; use **Fit to rig height** if needed.
4. Check the automatic bone mapping, or open **Mapping...** to match bones manually.
5. Click **Import as animation** to add the result as a new 2D animation. The same clip can be imported again from another angle.

### 7. Export

Open the **More** tab:

- **Export skin to layers** — write the capsule skin of the current pose into the generated `PixRig` layer group.
- **Export animation to layers** — write all frames of the active animation into layers.
- Existing generated `PixRig` layers are replaced; your original layers and Paint Sheets are kept.
- **Save rig into sprite** saves immediately. Normally the rig autosaves into `sprite.data.pixrig` on every edit.
- Undo/Redo works in the workspace (`Ctrl+Z`, `Ctrl+Y` or `Ctrl+Shift+Z`).

## Tool reference

| Tool | Action |
|---|---|
| **Select** | Select and inspect a bone |
| **Draw bone** (`Create`) | Drag to draw a bone; start on a tip to connect |
| **Edit** | Drag bone endpoints or body in Rest |
| **Link** | Drag a child onto a parent; release on tip to connect |
| **Delete** | Click a bone to delete it |
| **Radius** | Drag a joint or its radius ring outward/inward to change thickness |
| **Rotate** (`Pose`) | Rotate a bone in Assemble or write a rotation key in Animate |
| **Move** | Move a bone with children (Shift = whole character) |
| **IK** | Drag a limb ring to bend a connected IK chain |
| **Pan** | Drag to pan; mouse wheel zooms |

Keyboard tool shortcuts: `C`/`1` Draw, `E`/`2` Edit, `L`/`3` Link, `D`/`4` Delete, `R`/`5` Radius, `P`/`6` Rotate, `M`/`7` Move. Right-drag or middle-drag pans the canvas.

## Build from source

Requires Python 3 and a Lua runtime (`texlua` / Lua 5.3+ recommended) for the tests.

```sh
python3 build.py
```

This bundles `entry.lua` and `pixrig/*.lua` into `dist/main.lua` and creates `dist/pixelbone-<version>.aseprite-extension`.

Run the automated checks from the repository root:

```sh
texlua tests/test_rig.lua
texlua tests/test_templates.lua
texlua tests/test_assembly.lua
texlua tests/test_art_layers.lua
texlua tests/test_import.lua
texlua tests/test_bind_ext.lua
texlua tests/test_gap_close.lua
texlua tests/test_ik_bend.lua
texlua tests/harness_workspace.lua
texlua tests/harness_bundle.lua
texlua tests/harness_sizes.lua
texlua tests/harness_import.lua
```

## Project layout

- `pixrig/rig.lua` — rig model: bones, radii, groups, mirror, Assembly, animations, IK, FK pose.
- `pixrig/skin.lua`, `pixrig/export.lua` — capsule skin rasterization and layered sprite export.
- `pixrig/paint.lua`, `pixrig/binding.lua`, `pixrig/bind_ext.lua` — Paint Sheets and artwork binding.
- `pixrig/vmath.lua`, `pixrig/glb.lua`, `pixrig/clip.lua`, `pixrig/retarget.lua` — 3D GLB/clip import and retargeting.
- `pixrig/ui.lua`, `pixrig/ui_import.lua` — owner-drawn workspace, timeline and import windows.
- `pixrig/store.lua`, `pixrig/json.lua`, `pixrig/view.lua` — `sprite.data` persistence, JSON and viewport.
- `entry.lua` — Aseprite command registration.
- `tests/` — logic tests and mock Aseprite UI harnesses.
- `RELEASE_*.md` — release notes and known limitations.

## Known limitations

- The target environment is Aseprite 1.3-rc4-dev; some newer UI features are covered by mock tests but have not been exercised inside every Aseprite build.
- Only the first frame of a Paint Sheet source is read; animated source cels are not supported.
- Editing bones in Rest after painting can change automatic binding positions for `[bone group N]` layers; use explicit `[bone N]` layers for accessories or lock binding geometry with Binding+.
- The 3D importer supports `.glb` up to 100 MB, but not `.gltf` with external `.bin`, FBX, BVH, sparse accessors, mesh compression or `KHR_animation_pointer`; only skeletal animation is imported (no mesh/skin weights).
- The Pose library and onion-skin settings are session-only and are not saved into the sprite.

## License

MIT — see [LICENSE](LICENSE).
