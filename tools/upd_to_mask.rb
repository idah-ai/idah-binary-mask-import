#!/usr/bin/env ruby
# frozen_string_literal: true

# UPD Annotation to PNG Mask Converter
#
# Extracts annotations from a UPD file and renders them as PNG mask images.
# Supports:
#   - idah-image:mask          (binary masks from tile-based RLE encoding)
#   - idah-image:bounding-box  (bounding box outlines)
#   - idah-image:circle        (circle outlines)
#   - idah-image:line          (line strokes)
#
# Per-category masks are grayscale (white = shape, black = background).
# A combined RGB mask is also generated showing each category in a distinct color.
#
# Usage:
#   ruby upd_to_mask.rb \
#     --input /path/to/export.upd \
#     --output-dir /path/to/output_masks/ \
#     --shape-types mask,bounding-box,circle,line

require "json"
require "base64"
require "optparse"
require "fileutils"
require "shellwords"
require_relative "../lib/mask_converter"

# ---------------------------------------------------------------------------
# UPD CLI wrapper
# ---------------------------------------------------------------------------
class UpdCli
  def initialize(path)
    @cli = find_updcli(path)
  end

  def list_entry_ids(upd_file)
    output = run_cmd("#{@cli} --input #{Shellwords.escape(upd_file)} entry list")
    parse_id_list(output, json: true)
  end

  def list_annotation_ids(upd_file)
    output = run_cmd("#{@cli} --input #{Shellwords.escape(upd_file)} annotation list")
    parse_id_list(output, json: true)
  end

  def show_entry(upd_file, entry_id)
    output = run_cmd("#{@cli} --input #{Shellwords.escape(upd_file)} entry show --id #{Shellwords.escape(entry_id)}")
    parse_json_from_log(output)
  end

  def show_annotation(upd_file, annotation_id)
    output = run_cmd("#{@cli} --input #{Shellwords.escape(upd_file)} annotation show --id #{Shellwords.escape(annotation_id)}")
    parse_json_from_log(output)
  end

  private

  def find_updcli(path)
    return path if File.file?(path)
    candidates = [path, "updcli-static", "/tmp/updcli-linux-amd64", "/tmp/updcli"]
    candidates.each { |c| return c if File.file?(c) }
    found = `which #{Shellwords.escape(path)} 2>/dev/null`.strip
    return found unless found.empty?
    raise <<~MSG
      updcli not found. Download from https://github.com/idah-ai/idah
    MSG
  end

  def run_cmd(cmd)
    output = `#{cmd} 2>&1`
    raise "updcli command failed:\n  #{cmd}\n#{output}" unless $?.success?
    output
  end

  def parse_json_from_log(output)
    stripped = output.strip
    return nil if stripped.empty?
    colon_idx = stripped.index(": ")
    return nil unless colon_idx
    json_str = stripped[(colon_idx + 2)..]
    return nil if json_str.nil? || json_str.empty?
    JSON.parse(json_str)
  rescue JSON::ParserError
    nil
  end

  def parse_id_list(output, json: false)
    ids = []
    output.each_line do |line|
      stripped = line.strip
      next if stripped.empty?
      next if stripped.include?("No entries found") || stripped.include?("No annotation found") || stripped.include?("No datasets found")
      if json
        colon_idx = stripped.index(": ")
        next unless colon_idx
        json_str = stripped[(colon_idx + 2)..]
        next if json_str.nil? || json_str.empty?
        begin
          data = JSON.parse(json_str)
          ids << data["id"] if data["id"]
        rescue JSON::ParserError
        end
      else
        ids << stripped if stripped.match?(/^[0-9a-f-]+$/i)
      end
    end
    ids
  end
end

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

SHAPE_TYPE_MASK          = "idah-image:mask"
SHAPE_TYPE_BOUNDING_BOX  = "idah-image:bounding-box"
SHAPE_TYPE_CIRCLE        = "idah-image:circle"
SHAPE_TYPE_LINE          = "idah-image:line"
SUPPORTED_SHAPE_TYPES    = [SHAPE_TYPE_MASK, SHAPE_TYPE_BOUNDING_BOX, SHAPE_TYPE_CIRCLE, SHAPE_TYPE_LINE].freeze

SHAPE_TYPE_SHORT_NAMES = {
  "mask"          => SHAPE_TYPE_MASK,
  "bounding-box"  => SHAPE_TYPE_BOUNDING_BOX,
  "bb"            => SHAPE_TYPE_BOUNDING_BOX,
  "circle"        => SHAPE_TYPE_CIRCLE,
  "line"          => SHAPE_TYPE_LINE,
}.freeze

def main
  options = parse_options

  updcli = UpdCli.new(options[:updcli])
  decoder = MaskDecoder.new
  writer = PngWriter.new

  output_dir = options[:output_dir]
  FileUtils.mkdir_p(output_dir)

  # Step 1: List all entries and annotations
  entries = updcli.list_entry_ids(options[:input])
  annotation_ids = updcli.list_annotation_ids(options[:input])

  # Filter entries when --entry-ids is specified
  if options[:entry_ids]
    selected = options[:entry_ids]
    entries = entries.select { |eid| selected.include?(eid) }
    puts "  Filtered to #{entries.length} entries by --entry-ids"
  end

  puts "  Found #{entries.length} entries, #{annotation_ids.length} annotations"

  # Step 2: Fetch entry metadata
  entry_info = {}
  entries.each do |eid|
    entry_data = updcli.show_entry(options[:input], eid)
    next unless entry_data

    metadata = entry_data["metadata"] || {}
    name = metadata["Name"] || eid
    img_w = normalize_dim_value(metadata["Width"])
    img_h = normalize_dim_value(metadata["Height"])

    entry_info[eid] = { name: name, width: img_w, height: img_h }
  end

  # Step 5: Write individual mask files and combined masks
  success = 0
  combined_count = 0

  entry_masks.each_value do |entry_data|
    entry_name = entry_data[:entry_name]
    masks = entry_data[:masks]

    masks_by_category = {}
    masks.each do |m|
      cat = m[:category]
      masks_by_category[cat] ||= []
      masks_by_category[cat] << m
    end

    masks_by_category.each do |category, cat_masks|
      cat_masks = cat_masks.sort_by { |m| m[:shape_type] == SHAPE_TYPE_MASK ? 0 : 1 }
      merged = Array.new(entry_data[:height]) { Array.new(entry_data[:width], 0) }
      cat_masks.each do |m|
        h = m[:height]
        w = m[:width]
        h.times do |y|
          next if y >= entry_data[:height]
          row = m[:image][y]
          w.times do |x|
            next if x >= entry_data[:width]
            merged[y][x] = 1 if row[x] == 1
          end
        end
      end

      if category && !category.empty?
        safe_category = category.tr("/", "_")
        cat_dir = File.join(output_dir, safe_category)
        FileUtils.mkdir_p(cat_dir)
        output_path = File.join(cat_dir, "#{entry_name}.png")
      else
        output_path = File.join(output_dir, "#{entry_name}.png")
      end

      writer.write(merged, output_path)
      puts "    → #{output_path}"
      success += 1
    end

    # Combined mask
    categorized_masks = masks.select { |m| m[:category] && !m[:category].empty? }
    next if categorized_masks.empty?

    combined = Array.new(entry_data[:height]) { Array.new(entry_data[:width], 0) }

    sorted_masks = categorized_masks.sort_by { |m| m[:shape_type] == SHAPE_TYPE_MASK ? 0 : 1 }
    sorted_masks.each do |m|
      idx = global_category_indices[m[:category]] || 1
      h = m[:height]
      w = m[:width]
      h.times do |y|
        next if y >= entry_data[:height]
        w.times do |x|
          next if x >= entry_data[:width]
          combined[y][x] = idx if m[:image][y][x] == 1
        end
      end
    end

    combined_dir = File.join(output_dir, "combined")
    FileUtils.mkdir_p(combined_dir)
    combined_path = File.join(combined_dir, "#{entry_name}.png")
    writer.write_combined(combined, combined_path)
    puts "    → #{combined_path} (combined, #{categorized_masks.length} categories)"
    combined_count += 1
  end

  puts "\nDone: #{success} individual mask(s) extracted, #{combined_count} combined mask(s) generated, #{skipped} skipped"
end

def normalize_dim_value(val)
  return nil if val.nil?
  val = val.to_s.strip
  return nil if val.empty?
  val.to_i
end

# ── CLI ───────────────────────────────────────────────────────────────

def parse_options
  options = { updcli: "updcli", output_dir: "./mask_output" }

  OptionParser.new do |opts|
    opts.banner = "Usage: #{$PROGRAM_NAME} [options]"

    opts.on("--input UPD_FILE", "Path to the UPD file") do |v|
      options[:input] = v
    end

    opts.on("--output-dir DIR", "Output directory for mask PNGs (default: ./mask_output)") do |v|
      options[:output_dir] = v
    end

    opts.on("--updcli PATH", "Path to updcli binary (default: updcli)") do |v|
      options[:updcli] = v
    end

    opts.on("--shape-types TYPES", "Comma-separated shape types to include (default: all). " \
                                   "Options: mask, bounding-box (bb), circle, line.") do |v|
      selected = v.split(",").map(&:strip).map(&:downcase)
      types = selected.map { |s| SHAPE_TYPE_SHORT_NAMES[s] }
      missing = selected.zip(types).select { |_, t| t.nil? }.map(&:first)
      unless missing.empty?
        puts "Unknown shape type(s): #{missing.join(', ')}. Valid options: #{SHAPE_TYPE_SHORT_NAMES.keys.join(', ')}"
        exit 1
      end
      options[:shape_types] = types
    end

    opts.on("--entry-ids IDS", "Comma-separated entry IDs to process (default: all)") do |v|
      options[:entry_ids] = v.split(",").map(&:strip)
    end

    opts.on("-h", "--help", "Print help") do
      puts opts
      exit
    end
  end.parse!

  unless options[:input]
    puts "Missing required option: --input"
    puts "Usage: #{$PROGRAM_NAME} --input <upd_file> [--output-dir <dir>]"
    exit 1
  end

  unless File.exist?(options[:input])
    puts "Error: input file not found: #{options[:input]}"
    exit 1
  end

  options
end

main if $PROGRAM_NAME == __FILE__

