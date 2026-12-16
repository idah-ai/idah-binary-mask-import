#!/usr/bin/env ruby
# frozen_string_literal: true

# IDAH Mask Export Script
#
# Reads the annotation JSON file (e.g. Untitled-3.json) and reconstructs
# the binary mask PNG for every annotation whose dimension type is
# "idah-image:mask".
#
# Reconstruction logic:
#   1. For each mask annotation, extract the tile‑XxY RLE entries
#   2. Decode each tile (128×128) from RLE → flat binary buffer
#   3. Assemble the tiles into a full-size mask using the specified
#      image dimensions (--width / --height, or derived from --images-dir)
#   4. Write the mask PNG to the export folder
#
# Usage:
#   # With explicit dimensions (no source images needed):
#   ruby export_masks.rb \
#     --input Untitled-3.json \
#     --export-dir /path/to/exports \
#     --width 1920 --height 1080 \
#     [--category phase-delta] \
#     [--invert]
#
#   # Derive dimensions from source images:
#   ruby export_masks.rb \
#     --input Untitled-3.json \
#     --images-dir /path/to/images \
#     --export-dir /path/to/exports

require "optparse"
require "fileutils"
require "json"
require "chunky_png"
require_relative "../lib/mask_converter"

options = {
  input: "Untitled-3.json",
  images_dir: nil,
  export_dir: nil,
  width: nil,
  height: nil,
  category: nil,
  invert: false,
  verbose: false
}

OptionParser.new do |opts|
  opts.banner = "Usage: ruby export_masks.rb [options]"

  opts.on("--input PATH", "Path to the annotation JSON file (default: #{options[:input]})") do |v|
    options[:input] = v
  end

  opts.on("--images-dir DIR", "Directory containing source images (optional, used for auto-dimensions and naming)") do |v|
    options[:images_dir] = v
  end

  opts.on("--export-dir DIR", "Directory where mask PNG files will be written (required)") do |v|
    options[:export_dir] = v
  end

  opts.on("--width W", Integer, "Original image width in pixels (required if --images-dir not given)") do |v|
    options[:width] = v
  end

  opts.on("--height H", Integer, "Original image height in pixels (required if --images-dir not given)") do |v|
    options[:height] = v
  end

  opts.on("--category CATEGORY", "Only export masks for this category (e.g. 'phase-delta')") do |v|
    options[:category] = v
  end

  opts.on("--invert", "Invert mask colours (black = mask, white = background)") do
    options[:invert] = true
  end

  opts.on("--verbose", "Print detailed per-tile progress") do |v|
    options[:verbose] = true
  end

  opts.on("-h", "--help", "Prints help") do
    puts opts
    exit
  end
end.parse!

# ── Validate options ──────────────────────────────────────────────────────

abort "ERROR: --export-dir is required" unless options[:export_dir]
abort "ERROR: Input file not found: #{options[:input]}" unless File.exist?(options[:input])

# Must have either --width/--height or --images-dir
if options[:width].nil? || options[:height].nil?
  if options[:images_dir].nil?
    abort "ERROR: Provide either --width/--height or --images-dir (to auto-detect dimensions)"
  end
  abort "ERROR: Images directory not found: #{options[:images_dir]}" unless Dir.exist?(options[:images_dir])
end
# ── Load JSON annotations ─────────────────────────────────────────────────

raw = File.read(options[:input])
json_data = JSON.parse(raw)
annotations = json_data["data"]

unless annotations.is_a?(Array)
  abort "ERROR: Input JSON does not contain a 'data' array"
end

# ── Filter mask annotations ───────────────────────────────────────────────

mask_annotations = annotations.select do |ann|
  dims = ann.dig("attributes", "dimensions")
  next false unless dims.is_a?(Hash)
  next false unless dims["type"] == "idah-image:mask"

  if options[:category]
    next ann.dig("attributes", "annotation", "category") == options[:category]
  end

  true
end

if mask_annotations.empty?
  msg = options[:category] ? " for category '#{options[:category]}'" : ""
  abort "ERROR: No idah-image:mask annotations found#{msg} in #{options[:input]}"
end

puts "Found #{mask_annotations.length} mask annotation(s)" \
     "#{options[:category] ? " (category: #{options[:category]})" : ""}"

# ── Ensure export directory exists ─────────────────────────────────────────

FileUtils.mkdir_p(options[:export_dir])

# ── RLE decoder ───────────────────────────────────────────────────────────

rle_decoder = RleEncoder.new

# ── Group mask annotations by entry_id ────────────────────────────────────
# Multiple annotations may belong to the same entry; export one mask per entry.

annotations_by_entry = {}
mask_annotations.each do |ann|
  eid = ann.dig("attributes", "entry_id") || "unknown"
  annotations_by_entry[eid] ||= []
  annotations_by_entry[eid] << ann
end

puts "  Spanning #{annotations_by_entry.length} unique entry/entries" if options[:verbose]

# ── Prepare source image list (if --images-dir provided) ──────────────────

sorted_source_stems = []
if options[:images_dir]
  source_images = {}
  Dir.children(options[:images_dir]).each do |f|
    next unless f.match?(/\.(png|jpg|jpeg|tif|tiff)$/i)
    stem = File.basename(f, File.extname(f)).downcase
    source_images[stem] = File.join(options[:images_dir], f)
  end

  if source_images.empty?
    abort "ERROR: No supported images found in #{options[:images_dir]}"
  end

  sorted_source_stems = source_images.keys.sort
  puts "  Found #{sorted_source_stems.length} source image(s) for auto-dimensions" if options[:verbose]

  if annotations_by_entry.length > sorted_source_stems.length
    puts "  WARNING: #{annotations_by_entry.length} entries but only " \
         "#{sorted_source_stems.length} source images — some entries may lack dimensions"
  end
end

# ── Process each entry's mask annotations ─────────────────────────────────

success_count = 0
error_count   = 0
skipped_count = 0

annotations_by_entry.each_with_index do |(entry_id, anns), entry_idx|
  # Use the first annotation's category for naming
  category = anns.first.dig("attributes", "annotation", "category") || "unknown"
  dims     = anns.first["attributes"]["dimensions"]

  puts "\n--- [#{entry_idx + 1}/#{annotations_by_entry.length}] Entry: #{entry_id} ---"
  puts "  Category: #{category}"
  puts "  Annotations in this entry: #{anns.length}" if options[:verbose]

  begin
    # ── Determine image dimensions ─────────────────────────────────────
    if options[:width] && options[:height]
      # Use explicit dimensions from command line
      img_width  = options[:width]
      img_height = options[:height]
      source_stem = nil

    elsif options[:images_dir]
      # Derive dimensions from the next available source image
      source_stem = sorted_source_stems[entry_idx]
      unless source_stem
        # Fall back to tile-derived dimensions
        max_col = 0
        max_row = 0
        anns.each do |a|
          a["attributes"]["dimensions"].each_key do |k|
            m = k.match(/tile-(\d+)x(\d+)/)
            next unless m
            col = m[1].to_i
            row = m[2].to_i
            max_col = col if col > max_col
            max_row = row if row > max_row
          end
        end
        img_width  = (max_col + 1) * TILE_SIZE
        img_height = (max_row + 1) * TILE_SIZE
        puts "  WARNING: no source image available — using tile-derived size (#{img_width}x#{img_height})"
      else
        src_path = source_images[source_stem]
        begin
          src_img = ChunkyPNG::Image.from_file(src_path)
          img_width  = src_img.width
          img_height = src_img.height
          puts "  Source: #{File.basename(src_path)} (#{img_width}x#{img_height})" if options[:verbose]
        rescue ChunkyPNG::Exception => e
          max_col = 0
          max_row = 0
          anns.each do |a|
            a["attributes"]["dimensions"].each_key do |k|
              m = k.match(/tile-(\d+)x(\d+)/)
              next unless m
              col = m[1].to_i
              row = m[2].to_i
              max_col = col if col > max_col
              max_row = row if row > max_row
            end
          end
          img_width  = (max_col + 1) * TILE_SIZE
          img_height = (max_row + 1) * TILE_SIZE
          puts "  WARNING: cannot read '#{File.basename(src_path)}': #{e.message}" if options[:verbose]
        end
      end
    else
      # Fallback: compute from max tile index
      max_col = 0
      max_row = 0
      anns.each do |a|
        a["attributes"]["dimensions"].each_key do |k|
          m = k.match(/tile-(\d+)x(\d+)/)
          next unless m
          col = m[1].to_i
          row = m[2].to_i
          max_col = col if col > max_col
          max_row = row if row > max_row
        end
      end
      img_width  = (max_col + 1) * TILE_SIZE
      img_height = (max_row + 1) * TILE_SIZE
      source_stem = nil
    end

    # ── Build the mask image from all annotations for this entry ──────
    bg_color = options[:invert] ? ChunkyPNG::Color::WHITE : ChunkyPNG::Color::BLACK
    mask_image = ChunkyPNG::Image.new(img_width, img_height, bg_color)

    total_tiles = 0
    anns.each do |ann|
      adims = ann["attributes"]["dimensions"]
      tile_keys = adims.keys.select { |k| k.start_with?("tile-") }

      tile_keys.each do |tk|
        m = tk.match(/tile-(\d+)x(\d+)/)
        next unless m
        col = m[1].to_i
        row = m[2].to_i
        rle_str = adims.dig(tk, "rle")
        next if rle_str.nil? || rle_str.empty?

        flat = rle_decoder.decode(rle_str, TILE_SIZE, TILE_SIZE)

        TILE_SIZE.times do |py|
          TILE_SIZE.times do |px|
            img_x = col * TILE_SIZE + px
            img_y = row * TILE_SIZE + py
            next if img_x >= img_width || img_y >= img_height

            if flat[py * TILE_SIZE + px] == 1
              color = options[:invert] ? ChunkyPNG::Color::BLACK : ChunkyPNG::Color::WHITE
              mask_image[img_x, img_y] = color
            end
          end
        end
        total_tiles += 1
      end
    end

    # ── Determine export filename ─────────────────────────────────────
    if source_stem
      export_stem = source_stem
    elsif options[:images_dir] && sorted_source_stems[entry_idx]
      export_stem = sorted_source_stems[entry_idx]
    else
      export_stem = "mask_entry_#{entry_id[0, 8]}"
    end

    export_filename = "#{export_stem}_mask.png"
    export_path = File.join(options[:export_dir], export_filename)

    mask_image.save(export_path)
    puts "  ✓ #{export_filename} (#{img_width}x#{img_height}, #{total_tiles} tiles)"
    success_count += 1

  rescue StandardError => e
    error_count += 1
    warn "  ✗ Failed: #{e.message}"
    warn "    #{e.backtrace&.first(3)&.join("\n    ")}"
  end
end

# ── Summary ────────────────────────────────────────────────────────────────

puts "\n" + "=" * 55
puts "Export complete"
puts "  JSON file:      #{options[:input]}"
puts "  Export folder:  #{options[:export_dir]}"
puts "  Entries:        #{annotations_by_entry.length}"
puts "  Successful:     #{success_count}"
puts "  Skipped:        #{skipped_count}"
puts "  Failed:         #{error_count}"
puts "=" * 55