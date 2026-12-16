#!/usr/bin/env ruby
# frozen_string_literal: true

# Annotation JSON to PNG Mask Converter
#
# Reads a JSON annotation file (e.g. export/U2-Tx100.tif.json) and renders
# all annotations (mask, circle, line) as PNG mask images.
#
# Output per entry:
#   {entry_name}.txt                  YOLO-format annotations
#   {category}/{entry_name}.png       Per-category binary mask (white = shape)
#   combined/{entry_name}.png         RGB mask: each category in a distinct color
#   category_colors.txt               Reference file mapping categories to colors
#
# Usage:
#   ruby json_to_mask.rb --input export/U2-Tx100.tif.json \
#     --export-dir ./masks --images-dir ./images
#   ruby json_to_mask.rb --input export/U2-Tx100.tif.json \
#     --export-dir ./masks --width 1920 --height 1080

require "json"
require "optparse"
require "fileutils"
require "set"
require_relative "../lib/mask_converter"

# ── Main ──────────────────────────────────────────────────────────────────

def main
  options = parse_options
  raw = File.read(options[:input])
  json_data = JSON.parse(raw)
  annotations = json_data["data"]
  abort "ERROR: Input JSON does not contain a 'data' array" unless annotations.is_a?(Array)
  puts "Loaded #{annotations.length} annotation(s) from #{options[:input]}"

  types_found = annotations.map { |a| a.dig("attributes", "dimensions", "type") }.uniq
  puts "  Shape types: #{types_found.join(', ')}"

  # Filter by user-selected shape types
  if options[:shape_types]
    annotations = annotations.select { |a| options[:shape_types].include?(a.dig("attributes", "dimensions", "type")) }
    puts "  Filtered to #{annotations.length} annotation(s), types: #{options[:shape_types].join(', ')}"
  end

  abort "ERROR: No annotations to process" if annotations.empty?

  # Group by entry_id
  ann_by_entry = {}
  annotations.each do |ann|
    eid = ann.dig("attributes", "entry_id") || "unknown"
    ann_by_entry[eid] ||= []
    ann_by_entry[eid] << ann
  end
  puts "  Entries: #{ann_by_entry.length}"

  # Filter by --entry-ids
  if options[:entry_ids]
    ann_by_entry.select! { |eid, _| options[:entry_ids].include?(eid) }
    puts "  Filtered entries: #{ann_by_entry.length}"
  end

  abort "ERROR: No entries to process" if ann_by_entry.empty?

  # Load source images listing for entry naming
  source_stems = []
  if options[:images_dir] && Dir.exist?(options[:images_dir])
    source_stems = Dir.children(options[:images_dir])
                      .select { |f| f.match?(/\.(png|jpg|jpeg|tif|tiff)$/i) }
                      .map { |f| File.basename(f, File.extname(f)) }
                      .sort
  end

  decoder = MaskDecoder.new
  writer = PngWriter.new

  # Collect all categories for global color mapping
  all_categories = Set.new

  # Build entry data — two-pass approach to avoid storing all individual masks
  entry_map = {}
  ann_by_entry.each_with_index do |(entry_id, anns), idx|
    entry_name = source_stems[idx] || entry_id

    # FIRST PASS: determine max dimensions and collect shape_types per category
    max_w = 0
    max_h = 0
    cat_shape_types = {} # category => Set of shape_types (for YOLO)

    anns.each do |ann|
      attrs = ann["attributes"]
      dims = attrs["dimensions"] || {}
      shape_type = dims["type"]
      category = attrs.dig("annotation", "category") || "unknown"
      all_categories << category

      w, h = determine_dimensions(dims, options)
      next if w.nil? || h.nil?

      max_w = w if w > max_w
      max_h = h if h > max_h

      cat_shape_types[category] ||= Set.new
      cat_shape_types[category] << shape_type
    end

    # Pre-allocate one merged binary array per category at final canvas size
    categories = {}
    cat_shape_types.each do |cat, shape_types|
      categories[cat] = {
        merged: Array.new(max_h) { Array.new(max_w, 0) },
        shape_types: shape_types.to_a
      }
    end

    entry_map[entry_id] = {
      entry_name: entry_name,
      width: max_w,
      height: max_h,
      categories: categories,
      anns: anns
    }

    # SECOND PASS: render each annotation directly onto the per-category accumulator
    anns.each do |ann|
      attrs = ann["attributes"]
      dims = attrs["dimensions"] || {}
      shape_type = dims["type"]
      category = attrs.dig("annotation", "category") || "unknown"

      w, h = determine_dimensions(dims, options)
      next if w.nil? || h.nil?

      merged = categories[category][:merged]
      render_onto(merged, shape_type, dims, w, h, decoder)
    end
  end

  output_dir = options[:export_dir]
  FileUtils.mkdir_p(output_dir)

  # Global category → color index mapping
  global_idx = {}
  all_categories.each_with_index { |cat, i| global_idx[cat] = i + 1 }

  # Write category_colors.txt
  colors_path = File.join(output_dir, "category_colors.txt")
  File.open(colors_path, "w") do |f|
    f.puts "Category-to-Color Mapping"
    f.puts "Generated from: #{options[:input]}"
    f.puts "=" * 60
    all_categories.each_with_index do |cat, i|
      ci = i + 1
      r, g, b = category_color(ci)
      f.puts "  #{cat.ljust(30)} → color #{ci} #%02x%02x%02x" % [r, g, b]
    end
    f.puts "\nIndex 0 (black) = non-masked areas."
  end
  puts "  → #{colors_path}"

  success = 0
  combined_count = 0
  entry_map.each_value do |entry|
    ename = entry[:entry_name]
    w = entry[:width]
    h = entry[:height]
    cats = entry[:categories]

    puts "\n--- #{ename} (#{w}x#{h}, #{cats.length} categories) ---"

    # ── Per-category binary masks ──────────────────────────────────────
    cats.each do |cat, cat_data|
      safe_cat = cat.tr("/ ", "_")
      cat_dir = File.join(output_dir, safe_cat)
      FileUtils.mkdir_p(cat_dir)
      cat_path = File.join(cat_dir, "#{ename}.png")
      writer.write(cat_data[:merged], cat_path)
      puts "  → #{cat_path}"
      success += 1
    end

    # ── TXT file (YOLO format) ────────────────────────────────────────
    txt_path = File.join(output_dir, "#{ename}.txt")
    File.open(txt_path, "w") do |f|
      cats.each do |cat, cat_data|
        class_id = global_idx[cat] || 0
        cat_data[:shape_types].each do |st|
          next if st == "idah-image:mask"  # skip masks for YOLO
          dims_for = nil
          entry[:anns].each do |a|
            d = a.dig("attributes", "dimensions") || {}
            if d["type"] == st && a.dig("attributes", "annotation", "category") == cat
              dims_for = d; break
            end
          end
          next unless dims_for
          bbox = compute_yolo_bbox(st, dims_for)
          next unless bbox
          f.puts "#{class_id - 1} #{bbox[0]} #{bbox[1]} #{bbox[2]} #{bbox[3]}"
        end
      end
    end
    puts "  → #{txt_path}"

    # ── Combined mask ──────────────────────────────────────────────────
    combined = Array.new(h) { Array.new(w, 0) }

    # Draw mask-type categories first (bottom layer) so non-mask shapes overwrite them
    cats.sort_by { |_, cd| cd[:shape_types].include?("idah-image:mask") ? 0 : 1 }.each do |cat, cat_data|
      ci = global_idx[cat] || 1
      img = cat_data[:merged]
      img.length.times do |y|
        next if y >= h
        img[0].length.times do |x|
          next if x >= w
          combined[y][x] = ci if img[y][x] == 1
        end
      end
    end

    combined_dir = File.join(output_dir, "combined")
    FileUtils.mkdir_p(combined_dir)
    combined_path = File.join(combined_dir, "#{ename}.png")
    writer.write_combined(combined, combined_path)
    puts "  → #{combined_path}"
    combined_count += 1
  end

  puts "\nDone: #{success} mask file(s), #{combined_count} combined, #{all_categories.length} categories"
end

# ── Shape rendering dispatcher ────────────────────────────────────────────

def render_onto(canvas, shape_type, dims, width, height, decoder)
  case shape_type
  when "idah-image:mask"
    shape = dims.select { |k, _| k.start_with?("tile-") }
    decoder.decode_into(canvas, shape, width, height)
  when "idah-image:bounding-box"
    points = dims["points"] || []
    ShapeRenderer.bounding_box_onto(canvas, width, height, points)
  when "idah-image:circle"
    points = dims["points"] || []
    radius = dims["radius"] || 0.0
    center = points.first || [0.5, 0.5]
    ShapeRenderer.circle_onto(canvas, width, height, center, radius)
  when "idah-image:line"
    points = dims["points"] || []
    point_a = points[0] || [0, 0]
    point_b = points[1] || [0, 0]
    ShapeRenderer.line_onto(canvas, width, height, point_a, point_b)
  end
end

# ── CLI ───────────────────────────────────────────────────────────────────

def parse_options
  options = {
    input: nil,
    export_dir: "./mask_output",
    images_dir: nil,
    width: nil,
    height: nil,
    shape_types: nil,
    entry_ids: nil
  }

  OptionParser.new do |opts|
    opts.banner = "Usage: ruby json_to_mask.rb [options]"

    opts.on("--input PATH", "Annotation JSON file (required)") do |v|
      options[:input] = v
    end

    opts.on("--export-dir DIR", "Output directory (default: ./mask_output)") do |v|
      options[:export_dir] = v
    end

    opts.on("--images-dir DIR", "Source images directory (auto-dimensions + naming)") do |v|
      options[:images_dir] = v
    end

    opts.on("--width W", Integer, "Image width in pixels") do |v|
      options[:width] = v
    end

    opts.on("--height H", Integer, "Image height in pixels") do |v|
      options[:height] = v
    end

    opts.on("--shape-types TYPES", "Comma-separated types: idah-image:mask,circle,line") do |v|
      options[:shape_types] = v.split(",").map(&:strip)
    end

    opts.on("--entry-ids IDS", "Comma-separated entry UUIDs") do |v|
      options[:entry_ids] = v.split(",").map(&:strip)
    end

    opts.on("-h", "--help", "Print help") do
      puts opts; exit
    end
  end.parse!

  abort "ERROR: --input is required" unless options[:input]
  abort "ERROR: Input file not found: #{options[:input]}" unless File.exist?(options[:input])

  unless options[:width] && options[:height] || options[:images_dir]
    $stderr.puts "WARNING: neither --width/--height nor --images-dir given. " \
                 "Circle/line shapes may be skipped. Mask shapes use tile-derived dimensions."
  end

  options
end

main if $PROGRAM_NAME == __FILE__