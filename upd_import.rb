#!/usr/bin/env ruby
# frozen_string_literal: true

# IDAH UPD Mask Import Script
#
# Imports shape annotations (masks) from an UPD file into an EXISTING
# IDAH dataset, overwriting the per-category annotation on each entry,
# and creating the category when it is missing from the labeling config.
#
# UPD files are read with the `updcli` CLI tool distributed with IDAH.
#
# Usage:
#   ruby upd_import.rb \
#     --api-url https://idah.localhost:8443/ \
#     --api-key your-api-key \
#     --dataset-id 01a033ed-... \
#     --input /path/to/export.upd \
#     --updcli ./updcli

require "optparse"
require_relative "lib/idah_client"
require_relative "lib/upd_reader"
require_relative "lib/upd_importer"

options = {
  api_url: "https://idah.localhost:8443/",
  api_key: nil,
  dataset_id: nil,
  input: nil,
  updcli: "updcli",
  shape_type: nil,
  category: nil,
  entry_ids: nil,
  insecure: false,
  dry_run: false
}

OptionParser.new do |opts|
  opts.banner = "Usage: ruby upd_import.rb [options]"

  opts.on("--api-url URL", "IDAH API base URL (default: https://idah.localhost:8443/)") do |v|
    options[:api_url] = v
  end

  opts.on("--api-key KEY", "API key for authentication (required)") do |v|
    options[:api_key] = v
  end

  opts.on("--dataset-id ID", "Target IDAH dataset ID (required)") do |v|
    options[:dataset_id] = v
  end

  opts.on("--input FILE", "Path to the UPD export file (required)") do |v|
    options[:input] = v
  end

  opts.on("--updcli PATH", "Path to the updcli binary (default: updcli)") do |v|
    options[:updcli] = v
  end

  opts.on("--shape-type TYPE", "Shape type to import (default: #{UpdImporter::MASK_SHAPE_TYPE})") do |v|
    options[:shape_type] = v
  end

  opts.on("--category CATEGORY", "Only process this category (default: all)") do |v|
    options[:category] = v
  end

  opts.on("--entry-ids IDS", "Comma-separated entry IDs to process (default: all)") do |v|
    options[:entry_ids] = v.split(",").map(&:strip)
  end

  opts.on("--dry-run", "Print actions without calling the IDAH API") do
    options[:dry_run] = true
  end

  opts.on("--insecure", "Disable SSL certificate verification (use for self-signed certs)") do
    options[:insecure] = true
  end

  opts.on("-h", "--help", "Prints help") do
    puts opts
    exit
  end
end.parse!

# ── Validation ───────────────────────────────────────────────────────

%w[api_key dataset_id input].each do |key|
  abort "ERROR: --#{key.tr('_', '-')} is required" if options[key.to_sym].nil? || options[key.to_sym].to_s.empty?
end

abort "ERROR: input file not found: #{options[:input]}" unless File.exist?(options[:input])

# ── Run ──────────────────────────────────────────────────────────────

client = IdahClient.new(
  api_url: options[:api_url],
  api_key: options[:api_key],
  insecure: options[:insecure]
)
reader = UpdReader.new(cli_path: options[:updcli])
importer = UpdImporter.new(
  client: client,
  reader: reader,
  dataset_id: options[:dataset_id],
  input: options[:input],
  shape_type: options[:shape_type],
  category: options[:category],
  entry_ids: options[:entry_ids],
  dry_run: options[:dry_run]
)

puts "Authenticating..."
client.authenticate!
puts "Authenticated successfully"

puts "\nLoading dataset #{options[:dataset_id]}..."
summary = importer.run

# ── Summary ──────────────────────────────────────────────────────────

puts "\n" + "=" * 50
puts "Import complete"
puts "  Dataset ID:   #{options[:dataset_id]}"
puts "  Shape type:   #{importer.shape_type}"
puts "  Annotations:  #{summary[:total_annotations]} found in UPD file"
puts "  Groups:       #{summary[:groups]} entry/category combination(s)"
puts "  Categories added: #{summary[:categories_added].any? ? summary[:categories_added].join(', ') : 'none'}"
puts "  Successful:   #{summary[:imported]}"
puts "  Failed:       #{summary[:failed]}"
puts "  Skipped:      #{summary[:skipped]}"
puts "  (dry-run, no changes were made)" if options[:dry_run]
puts "=" * 50