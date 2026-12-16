#!/usr/bin/env ruby
# frozen_string_literal: true

# IDAH Annotation Import Script
#
# Reads a JSON file containing dataset:annotations entries and (re-)creates
# each annotation on the target IDAH instance via idah_client.
#
# Behaviour per dimension type:
#   • idah-image:line, idah-image:circle, … (non-mask)
#       → create_annotation with original dimensions + category; no shapes.
#   • idah-image:mask
#       → create_annotation with { type: "idah-image:mask", points: [] },
#         then write_shape for every tile‑XxY key found in the dimensions
#         object (each value is { "rle": "<base64>" }).
#
# Usage:
#   ruby import_annotations.rb \
#     --api-url https://idah.localhost:8443/ \
#     --api-key YOUR_API_KEY \
#     [--input Untitled-3.json] \
#     [--insecure]

require "optparse"
require "json"
require_relative "../lib/idah_client"

options = {
  api_url: "https://idah.localhost:8443/",
  api_key: nil,
  input: "Untitled-3.json",
  insecure: false,
  override_project_id: nil,
  override_dataset_id: nil,
  override_entry_id: nil
}

OptionParser.new do |opts|
  opts.banner = "Usage: ruby import_annotations.rb [options]"

  opts.on("--api-url URL", "IDAH API base URL (default: #{options[:api_url]})") do |v|
    options[:api_url] = v
  end

  opts.on("--api-key KEY", "API key for authentication") do |v|
    options[:api_key] = v
  end

  opts.on("--input PATH", "Path to the JSON input file (default: #{options[:input]})") do |v|
    options[:input] = v
  end

  opts.on("--project-id ID", "Override project_id (overwrites the value from the JSON file)") do |v|
    options[:override_project_id] = v
  end

  opts.on("--dataset-id ID", "Override dataset_id (overwrites the value from the JSON file)") do |v|
    options[:override_dataset_id] = v
  end

  opts.on("--entry-id ID", "Override entry_id (overwrites the value from the JSON file)") do |v|
    options[:override_entry_id] = v
  end

  opts.on("--insecure", "Disable SSL certificate verification (use for self-signed certs)") do
    options[:insecure] = true
  end

  opts.on("-h", "--help", "Prints help") do
    puts opts
    exit
  end
end.parse!

abort "ERROR: --api-key is required" unless options[:api_key]

# ── Load JSON input ────────────────────────────────────────────────────────

unless File.exist?(options[:input])
  abort "ERROR: Input file not found: #{options[:input]}"
end

raw = File.read(options[:input])
json_data = JSON.parse(raw)
annotations = json_data["data"]

unless annotations.is_a?(Array) && !annotations.empty?
  abort "ERROR: Input JSON does not contain a 'data' array with annotations"
end

puts "Loaded #{annotations.length} annotation(s) from #{options[:input]}"

# ── Authenticate with IDAH ─────────────────────────────────────────────────

client = IdahClient.new(
  api_url:     options[:api_url],
  api_key:     options[:api_key],
  insecure:    options[:insecure]
)

puts "Authenticating…"
client.authenticate!
puts "Authenticated OK"

# ── Process each annotation ────────────────────────────────────────────────

success_count   = 0
mask_count      = 0
non_mask_count  = 0
error_count     = 0

annotations.each_with_index do |ann, idx|
  attrs = ann["attributes"]
  project_id        = options[:override_project_id] || attrs["project_id"]
  dataset_id        = options[:override_dataset_id] || attrs["dataset_id"]
  entry_id          = options[:override_entry_id]   || attrs["entry_id"]
  shape_args    = attrs["shape_args"] || {}
  category          = attrs["category"]
  shape_type          = attrs["shape_type"]

  puts "\n--- [#{idx + 1}/#{annotations.length}] #{shape_type} | category: #{category} ---"

  begin
    if shape_type == "idah-image:mask"
      # ── Mask annotation ─────────────────────────────────────────────
      tile_keys = shape_args.keys.select { |k| k.start_with?("tile-") }

      if tile_keys.empty?
        puts "  WARNING: mask annotation has no tile keys, skipping"
        error_count += 1
        next
      end

      puts "  Creating mask annotation…"
      response = client.create_annotation(
        entry_id,
        shape_type: shape_type,
        category: category,
        shape_args: { type: "idah-image:mask", points: [] }
      )
      annotation_id = response["id"]
      raise "Failed to create annotation" unless annotation_id
      puts "  Annotation created: #{annotation_id}"

      # 4. Write each tile shape
      puts "  Writing #{tile_keys.length} tile shape(s)…"
      tile_keys.each_with_index do |tile_key, t_idx|
        rle_value = shape_args.dig(tile_key, "rle")
        unless rle_value
          puts "    WARNING: #{tile_key} has no 'rle' field, skipping"
          next
        end

        shape_value = { "rle" => rle_value }
        print "    [#{t_idx + 1}/#{tile_keys.length}] #{tile_key}…"
        client.write_shape(annotation_id, tile_key, shape_value)
        puts " done"
      end

      puts "  ✓ Mask annotation imported (#{tile_keys.length} tiles)"
      mask_count += 1

    else
      # ── Non-mask annotation (line, circle, etc.) ────────────────────
      puts "  Creating #{shape_type} annotation…"
      response = client.create_annotation(
        entry_id,
        shape_type: shape_type,
        category: category,
        shape_args: shape_args
      )
      annotation_id = response["id"]
      raise "Failed to create annotation" unless annotation_id
      puts "  Annotation created: #{annotation_id}"
      puts "  ✓ #{shape_type} annotation imported"
      non_mask_count += 1
    end

    success_count += 1

  rescue StandardError => e
    error_count += 1
    warn "  ✗ Failed: #{e.message}"
    warn "    #{e.backtrace&.first(3)&.join("\n    ")}"
  end
end

# ── Summary ────────────────────────────────────────────────────────────────

puts "\n" + "=" * 55
puts "Import complete"
puts "  Total processed: #{success_count + error_count}"
puts "  Successful:      #{success_count}"
puts "    Mask:          #{mask_count}"
puts "    Non-mask:      #{non_mask_count}"
puts "  Failed:          #{error_count}"
puts "=" * 55