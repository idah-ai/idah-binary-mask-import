# IDAH Binary Mask Dataset Import Scripts

A collection of Ruby scripts to import, export, and convert binary mask
annotations into/from [IDAH](https://github.com/idah-ai/idah).

## Requirements

- Ruby 3.0+
- `rack` gem (for MIME type detection in media uploads)
- `chunky_png` gem (for mask PNG encoding/decoding — optional but recommended)

Install dependencies:

```bash
gem install rack chunky_png
```

Or with Bundler:

```bash
bundle install
```

## Scripts Overview

| Script                                           | Purpose                                              |
| ------------------------------------------------ | ---------------------------------------------------- |
| [`main.rb`](#mainrb)                             | Import images + binary masks into a new IDAH dataset |
| [`upd_import.rb`](#upd_importrb)                 | Import annotations from UPD into an existing dataset |
| [`dataset_from_upd.rb`](#dataset_from_updrb)     | Create a new dataset + import entries from UPD       |
| [`import_entries.rb`](#import_entriesrb)         | Upload images and create entries in a dataset        |
| [`import_annotations.rb`](#import_annotationsrb) | Re-create annotations from a JSON export             |
| [`export_masks.rb`](#export_masksrb)             | Export mask annotations from JSON to PNG             |
| [`json_to_mask.rb`](#json_to_maskrb)             | Convert JSON annotations to PNG masks + YOLO labels  |
| [`upd_to_mask.rb`](#upd_to_maskrb)               | Convert UPD annotations to PNG masks                 |
| [`test_luminance.rb`](#test_luminancerb)         | Test luminance-based binarization logic              |

---

## `main.rb`

The primary import script. Creates a dataset (or reuses an existing one via
`--dataset-id`) and imports every image/mask pair found in the dataset
directory.

### Usage

```bash
ruby main.rb \
  --api-url http://localhost:3000 \
  --api-key your-api-key \
  --project-id proj_abc123 \
  --dataset-dir ./dataset_folder \
  --mask-category category_1 \
  --dataset-name "My Dataset"
```

### Options

| Option            | Required | Description                                                                             |
| ----------------- | -------- | --------------------------------------------------------------------------------------- |
| `--api-url`       | No       | IDAH API base URL (default: `https://idah.localhost:8443/`)                             |
| `--api-key`       | Yes      | API key for authentication                                                              |
| `--project-id`    | Yes      | Target project ID                                                                       |
| `--dataset-dir`   | Yes      | Root directory containing `images/` and `masks/` subdirectories                         |
| `--mask-category` | Yes      | Mask category name. Subdirectory name under `masks/` and the annotation category value. |
| `--dataset-name`  | No       | Name for the created dataset (default: "Imported Dataset")                              |
| `--dataset-id`    | No       | Existing dataset ID — skips dataset creation and imports directly                       |
| `--revert-mask`   | No       | Treat black pixels as mask and white as background (inverted from default)              |
| `--insecure`      | No       | Disable SSL certificate verification (use for self-signed certs)                        |

### Input Directory Structure

```
dataset_folder/
├── images/
│   ├── image_001.jpg
│   ├── image_002.tif
│   └── ...
└── masks/
    ├── category_1/
    │   ├── image_001.png
    │   ├── image_002.png
    │   └── ...
    └── category_2/
        ├── image_001.png
        ├── image_002.png
        └── ...
```

Images can be `.png`, `.jpg`, `.jpeg`, `.tif`, or `.tiff`. Masks must be
**PNG** files only. Images and masks are matched by **filename stem**
(the filename without its extension).

### Workflow (per pair)

1. **Upload image** to the Media service with correct MIME type
2. **Create entry** in the dataset linked to the uploaded media
3. **Encode mask** — splits into 128×128 tiles, RLE-encodes each tile,
   base64-encodes the result
4. **Create annotation** with the category

---

## `import_annotations.rb`

Reads a JSON file containing dataset:annotations entries and (re-)creates
each annotation on the target IDAH instance via the JSON-RPC API.

### Usage

```bash
ruby tools/import_annotations.rb \
  --api-url https://idah.localhost:8443/ \
  --api-key YOUR_API_KEY \
  --input Untitled-3.json
```

### Options

| Option         | Required | Description                                                 |
| -------------- | -------- | ----------------------------------------------------------- |
| `--api-url`    | No       | IDAH API base URL (default: `https://idah.localhost:8443/`) |
| `--api-key`    | Yes      | API key for authentication                                  |
| `--input`      | No       | Path to the JSON input file (default: `Untitled-3.json`)    |
| `--project-id` | No       | Override project_id from JSON                               |
| `--dataset-id` | No       | Override dataset_id from JSON                               |
| `--entry-id`   | No       | Override entry_id from JSON                                 |
| `--insecure`   | No       | Disable SSL certificate verification                        |

### Behaviour

- **idah-image:mask** annotations: creates the annotation with
  `{ type: "idah-image:mask", points: [] }`, then writes each tile‑XxY key
  as a separate `write_shape` call
- **Non-mask** annotations (line, circle, etc.): creates the annotation with
  the original shape_args as-is

---

## `export_masks.rb`

Reads an annotation JSON file and reconstructs binary mask PNGs for every
annotation whose dimension type is `idah-image:mask`.

### Usage

```bash
# With explicit dimensions:
ruby tools/export_masks.rb \
  --input Untitled-3.json \
  --export-dir /path/to/exports \
  --width 1920 --height 1080

# Derive dimensions from source images:
ruby tools/export_masks.rb \
  --input Untitled-3.json \
  --images-dir /path/to/images \
  --export-dir /path/to/exports
```

### Options

| Option         | Required | Description                                                   |
| -------------- | -------- | ------------------------------------------------------------- |
| `--input`      | No       | Path to the annotation JSON file (default: `Untitled-3.json`) |
| `--images-dir` | No       | Source images directory (auto-dimensions + naming)            |
| `--export-dir` | Yes      | Directory where mask PNG files will be written                |
| `--width`      | No       | Image width in pixels (required if --images-dir not given)    |
| `--height`     | No       | Image height in pixels (required if --images-dir not given)   |
| `--category`   | No       | Only export masks for this category                           |
| `--invert`     | No       | Invert mask colours (black = mask, white = background)        |
| `--verbose`    | No       | Print detailed per-tile progress                              |

---

## `json_to_mask.rb`

Reads a JSON annotation file and renders all annotations (mask, circle, line)
as PNG mask images. Supports per-category binary masks, combined RGB masks,
and YOLO-format annotation export.

### Usage

```bash
ruby tools/json_to_mask.rb \
  --input export/U2-Tx100.tif.json \
  --export-dir ./masks \
  --images-dir ./images

# With explicit dimensions:
ruby tools/json_to_mask.rb \
  --input export/U2-Tx100.tif.json \
  --export-dir ./masks \
  --width 1920 --height 1080
```

### Options

| Option          | Required | Description                                           |
| --------------- | -------- | ----------------------------------------------------- |
| `--input`       | Yes      | Annotation JSON file                                  |
| `--export-dir`  | No       | Output directory (default: `./mask_output`)           |
| `--images-dir`  | No       | Source images directory (auto-dimensions + naming)    |
| `--width`       | No       | Image width in pixels                                 |
| `--height`      | No       | Image height in pixels                                |
| `--shape-types` | No       | Comma-separated shape types to include (default: all) |
| `--entry-ids`   | No       | Comma-separated entry UUIDs to process (default: all) |

### Output structure

```
masks/
├── {category_1}/
│   └── {entry_name}.png         # Per-category binary mask
├── {category_2}/
│   └── {entry_name}.png
├── combined/
│   └── {entry_name}.png         # Combined RGB mask
├── {entry_name}.txt             # YOLO-format annotations
└── category_colors.txt          # Color reference file
```

### Shape types supported

- `idah-image:mask` — tile-based RLE decoded (128x128 tiles)
- `idah-image:circle` — rendered as 2px outline
- `idah-image:line` — rendered as ~2px thick stroke
- `idah-image:bounding-box` — rendered as 2px border

### Comparison: `export_masks.rb` vs `json_to_mask.rb`

Both scripts read annotation JSON files and produce PNG masks, but they target
different use cases:

| Feature                             | `export_masks.rb` |   `json_to_mask.rb`    |
| ----------------------------------- | :---------------: | :--------------------: |
| Mask shapes only                    |        ✅         |   ✅ (among others)    |
| Circle / line / bounding-box shapes |        ❌         |           ✅           |
| Per-category binary PNGs            |  ❌ (all merged)  | ✅ (one per category)  |
| Combined RGB mask overlay           |        ❌         |           ✅           |
| YOLO-format `.txt` export           |        ❌         |           ✅           |
| `--invert` colors                   |        ✅         |           ❌           |
| `--category` filter                 |        ✅         | ❌ (use `--entry-ids`) |
| `--shape-types` filter              |        ❌         |           ✅           |
| `--verbose` progress                |        ✅         |           ❌           |

**When to use which:**

- **`export_masks.rb`** — Quick extraction of binary mask PNGs from a JSON
  export. Simple, focused, with color inversion support.
- **`json_to_mask.rb`** — Full annotation visualization: per-category masks,
  combined RGB overlays, and YOLO training data. Handles all shape types.

---

---

## `upd_to_mask.rb`

Extracts annotations from a UPD file and renders them as PNG mask images.
Supports the same shape types as `json_to_mask.rb` but reads directly from
UPD format.

### Usage

```bash
ruby tools/upd_to_mask.rb \
  --input /path/to/export.upd \
  --output-dir /path/to/output_masks/ \
  --shape-types mask,bounding-box,circle,line
```

### Options

| Option          | Required | Description                                                        |
| --------------- | -------- | ------------------------------------------------------------------ |
| `--input`       | Yes      | Path to the UPD file                                               |
| `--output-dir`  | No       | Output directory for mask PNGs (default: `./mask_output`)          |
| `--updcli`      | No       | Path to `updcli` binary (default: `updcli`)                        |
| `--shape-types` | No       | Comma-separated shape types: mask, bounding-box (bb), circle, line |
| `--entry-ids`   | No       | Comma-separated entry IDs to process (default: all)                |

### Output structure

Same as `json_to_mask.rb`: per-category masks, combined RGB masks, and a
`category_colors.txt` reference file.

---

## `test_luminance.rb`

A quick test script for the luminance-based binarization logic used by
`MaskEncoder`. Prints brightness values and binarization results for a set
of sample pixel colors.

```bash
ruby test_luminance.rb
```

---

## Library Files

| File                         | Description                                                                                                     |
| ---------------------------- | --------------------------------------------------------------------------------------------------------------- |
| `lib/idah_client.rb`         | API client for IDAH (authentication, datasets, entries, annotations, media upload)                              |
| `lib/rle_encoder.rb`         | RLE codec (encode/decode) for binary mask tiles — matches the frontend codec                                    |
| `lib/mask_encoder.rb`        | Converts binary mask PNGs into the IDAH mask format (tile-based RLE)                                            |
| `lib/mask_converter.rb`      | Shared utilities: `RleDecoder`, `ShapeRenderer`, `MaskDecoder`, `PngWriter`, dimension helpers, category colors |
| `lib/upd_reader.rb`          | Reads UPD files via `updcli` CLI tool                                                                           |
| `lib/upd_dataset_creator.rb` | Creates a new IDAH dataset from UPD export                                                                      |
| `lib/upd_importer.rb`        | Imports UPD annotations into an existing IDAH dataset                                                           |

---

## Notes

- Resource keys for uploaded media are generated as UUID-based identifiers
  (first 16 hex chars without dashes) with the file extension, matching the
  frontend upload pattern.
- The MIME type is explicitly set in multipart upload requests using
  `Rack::Mime.mime_type()`, ensuring the correct type is stored
  (e.g. `image/png` instead of `application/octet-stream`).
- All mask scripts use the shared `lib/mask_converter.rb` library for RLE
  decoding, shape rendering, and PNG writing to avoid code duplication.
- Run with `--dry-run` first (when available) to review actions before
  making changes.

## License

FSL-1.1-ALv2 — see [LICENSE.md](LICENSE.md).

5. **Write tile shapes** — each tile stored as a separate annotation shape row
