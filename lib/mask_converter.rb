# frozen_string_literal: true

# Shared utilities for mask conversion (encoding, decoding, rendering, PNG I/O).
#
# Consolidates duplicated code across:
#   - other_script/json_to_mask.rb
#   - other_script/upd_to_mask.rb
#   - other_script/export_masks.rb
#
# Provides:
#   - RLE decoding (via RleEncoder from rle_encoder.rb)
#   - Shape rendering (bounding-box, circle, line) onto 2D pixel arrays
#   - Mask decoding (tile-based RLE → 2D pixel array)
#   - PNG writing (both grayscale and combined RGB) with/without chunky_png
#   - Dimension inference from tile keys
#   - Supported image extensions constant

require "zlib"

begin
  require "chunky_png"
  HAVE_CHUNKY_PNG = true
rescue LoadError
  HAVE_CHUNKY_PNG = false
end

require_relative "rle_encoder"

TILE_SIZE = 128

SUPPORTED_IMAGE_EXTENSIONS = %w[.png .jpg .jpeg .tif .tiff].freeze

# Pre-defined palette of maximally distinct colors (index 0 = background = black).
CATEGORY_COLORS = [
  [0, 0, 0],       # 0: background (black)
  [255, 0, 0],     # 1: red
  [0, 255, 0],     # 2: green
  [0, 0, 255],     # 3: blue
  [255, 255, 0],   # 4: yellow
  [255, 0, 255],   # 5: magenta
  [0, 255, 255],   # 6: cyan
  [255, 128, 0],   # 7: orange
  [128, 0, 255],   # 8: purple
  [128, 255, 0],   # 9: lime
  [255, 0, 128],   # 10: deep pink
  [0, 200, 128],   # 11: teal
  [128, 64, 0],    # 12: brown
  [0, 128, 128],   # 13: dark cyan
  [128, 0, 0],     # 14: maroon
  [0, 0, 128],     # 15: navy
].freeze

COLOR_NAMES = [
  "background",     # 0
  "red",            # 1
  "green",          # 2
  "blue",           # 3
  "yellow",         # 4
  "magenta",        # 5
  "cyan",           # 6
  "orange",         # 7
  "purple",         # 8
  "lime",           # 9
  "deep pink",      # 10
  "teal",           # 11
  "brown",          # 12
  "dark cyan",      # 13
  "maroon",         # 14
  "navy",           # 15
].freeze

# Return RGB triple for a category index (cycles through the palette).
def category_color(index)
  CATEGORY_COLORS[index % CATEGORY_COLORS.length]
end

# Return the filename stem (basename without extension).
def file_stem(filepath)
  ext = File.extname(filepath).downcase
  File.basename(filepath, ext)
end

# ---------------------------------------------------------------------------
# RLE Decoder helper (delegates to RleEncoder from rle_encoder.rb)
# ---------------------------------------------------------------------------
class RleDecoder
  def decode(rle, w, h)
    RleEncoder.new.decode(rle, w, h)
  end
end

# ---------------------------------------------------------------------------
# PngWriter — writes grayscale and combined RGB PNGs
# ---------------------------------------------------------------------------
class PngWriter
  # Write a grayscale (binary) mask PNG.
  # Image is a 2D array [y][x] of 0/1 values.
  def write(image, path)
    height = image.length
    width = image[0].length

    if HAVE_CHUNKY_PNG
      write_with_chunky_png(image, width, height, path)
    else
      write_minimal_grayscale(image, width, height, path)
    end
  end

  # Write a combined RGB mask where each category index maps to a distinct color.
  # The `combined_image` is a 2D array [y][x] of integer category indices (0 = background).
  def write_combined(combined_image, path)
    height = combined_image.length
    width = combined_image[0].length

    if HAVE_CHUNKY_PNG
      write_combined_chunky(combined_image, width, height, path)
    else
      write_minimal_color(combined_image, width, height, path)
    end
  end

  private

  def write_with_chunky_png(image, width, height, path)
    png = ChunkyPNG::Image.new(width, height)
    height.times do |y|
      width.times do |x|
        pixel = image[y][x]
        png[x, y] = pixel == 1 ? ChunkyPNG::Color::WHITE : ChunkyPNG::Color::BLACK
      end
    end
    png.save(path)
  end

  def write_combined_chunky(combined_image, width, height, path)
    png = ChunkyPNG::Image.new(width, height)
    height.times do |y|
      width.times do |x|
        idx = combined_image[y][x]
        r, g, b = category_color(idx)
        png[x, y] = ChunkyPNG::Color.rgb(r, g, b)
      end
    end
    png.save(path)
  end

  # Minimal PNG writer (no external dependencies) — grayscale.
  def write_minimal_grayscale(image, width, height, path)
    signature = [137, 80, 78, 71, 13, 10, 26, 10].pack("C*")
    ihdr_data = [width, height].pack("N2") + [8, 0, 0, 0, 0].pack("C5")
    ihdr = build_png_chunk("IHDR", ihdr_data)

    raw_data = +""
    height.times do |y|
      raw_data << 0x00
      width.times do |x|
        raw_data << (image[y][x] == 1 ? 255 : 0).chr
      end
    end

    compressed = Zlib::Deflate.deflate(raw_data)
    idat = build_png_chunk("IDAT", compressed)
    iend = build_png_chunk("IEND", "")

    File.open(path, "wb") do |f|
      f.write(signature)
      f.write(ihdr)
      f.write(idat)
      f.write(iend)
    end
  end

  # Minimal PNG writer — truecolor (RGB).
  def write_minimal_color(combined_image, width, height, path)
    signature = [137, 80, 78, 71, 13, 10, 26, 10].pack("C*")
    ihdr_data = [width, height].pack("N2") + [8, 2, 0, 0, 0].pack("C5")
    ihdr = build_png_chunk("IHDR", ihdr_data)

    raw_data = +""
    height.times do |y|
      raw_data << 0x00
      width.times do |x|
        idx = combined_image[y][x]
        r, g, b = category_color(idx)
        raw_data << r.chr << g.chr << b.chr
      end
    end

    compressed = Zlib::Deflate.deflate(raw_data)
    idat = build_png_chunk("IDAT", compressed)
    iend = build_png_chunk("IEND", "")

    File.open(path, "wb") do |f|
      f.write(signature)
      f.write(ihdr)
      f.write(idat)
      f.write(iend)
    end
  end

  def build_png_chunk(type, data)
    len = [data.bytesize].pack("N")
    crc = Zlib.crc32(type + data)
    len + type + data + [crc].pack("N")
  end
end

# ---------------------------------------------------------------------------
# Helper: determine image dimensions from annotation dimensions / CLI options
# ---------------------------------------------------------------------------

# Infer image dimensions from the annotation dimensions object.
# Falls back to tile-key-based inference for mask types.
#
# @param dims    [Hash] annotation dimensions (with "type" and optional "tile-" keys)
# @param options [Hash] CLI options (may include :width, :height)
# @return [Array(Integer, Integer), Array(nil, nil)] [width, height] or [nil, nil]
def determine_dimensions(dims, options)
  if options[:width] && options[:height]
    [options[:width], options[:height]]
  elsif dims["type"] == "idah-image:mask"
    tile_keys = dims.keys.select { |k| k.start_with?("tile-") }
    if tile_keys.any?
      max_col = max_row = 0
      tile_keys.each do |k|
        m = k.match(/tile-(\d+)x(\d+)/)
        next unless m
        max_col = m[1].to_i if m[1].to_i > max_col
        max_row = m[2].to_i if m[2].to_i > max_row
      end
      [(max_col + 1) * TILE_SIZE, (max_row + 1) * TILE_SIZE]
    else
      [nil, nil]
    end
  else
    [nil, nil]
  end
end

# Compute YOLO-format bounding box from shape dimensions.
def compute_yolo_bbox(shape_type, dims)
  case shape_type
  when "idah-image:circle"
    points = dims["points"] || []
    radius = dims["radius"] || 0.0
    center = points.first || [0.5, 0.5]
    [center[0], center[1], radius * 2, radius * 2]
  when "idah-image:line"
    points = dims["points"] || []
    point_a = points[0] || [0, 0]
    point_b = points[1] || [0, 0]
    xc = (point_a[0] + point_b[0]) / 2.0
    yc = (point_a[1] + point_b[1]) / 2.0
    w = (point_a[0] - point_b[0]).abs
    h = (point_a[1] - point_b[1]).abs
    w = 0.01 if w < 0.001
    h = 0.01 if h < 0.001
    [xc, yc, w, h]
  when "idah-image:bounding-box"
    points = dims["points"] || []
    xs = points.map(&:first)
    ys = points.map(&:last)
    xc = (xs.min + xs.max) / 2.0
    yc = (ys.min + ys.max) / 2.0
    [xc, yc, xs.max - xs.min, ys.max - ys.min]
  else nil
  end
end

class ShapeRenderer
  # Render a bounding box outline onto an existing canvas (modifies in-place).
  # Canvas is a 2D array [y][x] of 0/1 values.
  def self.bounding_box_onto(canvas, width, height, points)
    pixel_coords = points.map { |x, y| [(x * width).round, (y * height).round] }
    xs = pixel_coords.map(&:first)
    ys = pixel_coords.map(&:last)
    min_x = [xs.min, 0].max
    max_x = [xs.max, width - 1].min
    min_y = [ys.min, 0].max
    max_y = [ys.max, height - 1].min

    (min_x..max_x).each do |x|
      [min_y, min_y + 1].each { |y| canvas[y][x] = 1 if y >= 0 && y < height }
      [max_y - 1, max_y].each { |y| canvas[y][x] = 1 if y >= 0 && y < height }
    end
    (min_y..max_y).each do |y|
      [min_x, min_x + 1].each { |x| canvas[y][x] = 1 if x >= 0 && x < width }
      [max_x - 1, max_x].each { |x| canvas[y][x] = 1 if x >= 0 && x < width }
    end
  end

  # Render a bounding box as a standalone image (returns new 2D array).
  def self.bounding_box(width, height, points)
    image = Array.new(height) { Array.new(width, 0) }
    bounding_box_onto(image, width, height, points)
    image
  end

  # Render a circle outline onto an existing canvas (modifies in-place).
  # Uses a 2-pixel-wide outline.
  def self.circle_onto(canvas, width, height, center, radius)
    cx = (center[0] * width).round
    cy = (center[1] * height).round
    r  = (radius * [width, height].max).round
    r  = 1 if r < 1

    min_y = [cy - r, 0].max
    max_y = [cy + r, height - 1].min
    min_x = [cx - r, 0].max
    max_x = [cx + r, width - 1].min

    inner2 = (r - 2) * (r - 2)
    outer2 = (r + 2) * (r + 2)

    (min_y..max_y).each do |y|
      dy = y - cy
      dy2 = dy * dy
      row = canvas[y]
      (min_x..max_x).each do |x|
        dx = x - cx
        dist2 = dx * dx + dy2
        row[x] = 1 if dist2 >= inner2 && dist2 <= outer2
      end
    end
  end

  # Render a circle as a standalone image (returns new 2D array).
  def self.circle(width, height, center, radius)
    image = Array.new(height) { Array.new(width, 0) }
    circle_onto(image, width, height, center, radius)
    image
  end

  # Render a line stroke onto an existing canvas (modifies in-place).
  # Uses a ~2px thick stroke via distance-based approach.
  def self.line_onto(canvas, width, height, point_a, point_b)
    x0 = (point_a[0] * width).round
    y0 = (point_a[1] * height).round
    x1 = (point_b[0] * width).round
    y1 = (point_b[1] * height).round

    min_x = [[x0, x1].min - 2, 0].max
    max_x = [[x0, x1].max + 2, width - 1].min
    min_y = [[y0, y1].min - 2, 0].max
    max_y = [[y0, y1].max + 2, height - 1].min

    dx = x1 - x0
    dy = y1 - y0
    len2 = dx * dx + dy * dy

    (min_y..max_y).each do |y|
      row = canvas[y]
      (min_x..max_x).each do |x|
        if len2 == 0
          dist = Math.sqrt((x - x0) * (x - x0) + (y - y0) * (y - y0))
        else
          t = ((x - x0) * dx + (y - y0) * dy).to_f / len2
          t = 0.0 if t < 0.0
          t = 1.0 if t > 1.0
          proj_x = x0 + t * dx
          proj_y = y0 + t * dy
          dist = Math.sqrt((x - proj_x) * (x - proj_x) + (y - proj_y) * (y - proj_y))
        end
        row[x] = 1 if dist <= 1.5
      end
    end
  end

  # Render a line as a standalone image (returns new 2D array).
  def self.line(width, height, point_a, point_b)
    image = Array.new(height) { Array.new(width, 0) }
    line_onto(image, width, height, point_a, point_b)
    image
  end
end

# ---------------------------------------------------------------------------
# MaskDecoder — decodes tile-based RLE masks into 2D pixel arrays
# ---------------------------------------------------------------------------
class MaskDecoder
  def initialize
    @rle_decoder = RleDecoder.new
  end

  # Decode into an existing canvas (modifies in-place).
  # Canvas is a 2D array [y][x] of 0/1 values.
  def decode_into(canvas, shape, width, height)
    n_cols = (width.to_f / TILE_SIZE).ceil
    n_rows = (height.to_f / TILE_SIZE).ceil

    n_rows.times do |row|
      n_cols.times do |col|
        tile_key = "tile-#{col}x#{row}"
        tile_data = shape[tile_key]
        next if tile_data.nil?

        rle = tile_data.is_a?(Hash) ? tile_data["rle"] : tile_data
        next unless rle.is_a?(String) && !rle.empty?

        tile_pixels = @rle_decoder.decode(rle, TILE_SIZE, TILE_SIZE)

        TILE_SIZE.times do |py|
          img_y = row * TILE_SIZE + py
          next if img_y >= height

          row_canvas = canvas[img_y]
          base = py * TILE_SIZE

          TILE_SIZE.times do |px|
            img_x = col * TILE_SIZE + px
            next if img_x >= width

            row_canvas[img_x] = 1 if tile_pixels[base + px] == 1
          end
        end
      end
    end
  end

  # Decode into a new standalone image (returns new 2D array).
  def decode(shape, width, height)
    image = Array.new(height) { Array.new(width, 0) }
    decode_into(image, shape, width, height)
    image
  end
end
