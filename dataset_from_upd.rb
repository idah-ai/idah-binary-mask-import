#!/usr/bin/env ruby
# frozen_string_literal: true

# IDAH Dataset Creator from UPD Export
#
# Creates a brand-new IDAH dataset from an UPD export file and imports the
# annotated entries (one entry per entry that has annotations in the UPD
# file) together with all of their annotations (mask tiles, lines, circles,
# ...). The dataset's labeling configuration is carried over from the UPD.
#
# UPD files are read with the `updcli` CLI tool distributed with IDAH.
#
# Usage:
#   ruby dataset_from_upd.rb \
#     --api-url https://idah.localhost:8443/ \
#     --api-key your-api-key \
#     --project-id 019eb0e5-... \
#     --input /path/to/export.upd \
#     --updcli ./updcli

require "optparse"
require_relative "lib/idah_client"
require_relative "lib/upd_reader"
require_relative "lib/upd_dataset_creator"

options = {
  api_url: "https://idah.localhost:8443/",
  api_key: nil,
  project_id: nil,
  input: nil,
  updcli: "updcli",
  dataset_name: nil,
  entry_ids: nil,
  insecure: false,
  dry_run: false
}

OptionParser.new do |opts|
  opts.banner = "Usage: ruby dataset_from_upd.rb [options]"

  opts.on("--api-url URL", "IDAH API base URL (default: https://idah.localhost:8443/)") do |v|
    options[:api_url] = v
  end

  opts.on("--api-key KEY", "API key for authentication (required)") do |v|
    options[:api_key] = v
  end

  opts.on("--project-id ID", "Project the new dataset is created in (required)") do |v|
    options[:project_id] = v
  end

  opts.on("--input FILE", "Path to the UPD export file (required)") do |v|
    options[:input] = v
  end

  opts.on("--updcli PATH", "Path to the updcli binary (default: updcli)") do |v|
    options[:updcli] = v
  end

  opts.on("--dataset-name NAME", "Name for the new dataset (default: name from the UPD file)") do |v|
    options[:dataset_name] = v
  end

  opts.on("--entry-ids IDS", "Comma-separated entry IDs to import (default: all entries with annotations)") do |v|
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

%w[api_key project_id input].each do |key|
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
creator = UpdDatasetCreator.new(
  client: client,
  reader: reader,
  project_id: options[:project_id],
  input: options[:input],
  dataset_name: options[:dataset_name],
  entry_ids: options[:entry_ids],
  dry_run: options[:dry_run]
)

puts "Authenticating..."
client.authenticate!
puts "Authenticated successfully"

summary = creator.run

# ── Summary ──────────────────────────────────────────────────────────

puts "\n" + "=" * 50
puts "Dataset creation complete"
puts "  Source dataset: #{summary[:source_dataset] || 'n/a'}"
puts "  New dataset:    #{summary[:dataset_id] || '(dry-run)'}"
puts "  Name:           #{summary[:dataset_name]}"
puts "  Entries found:  #{summary[:entries]} (#{summary[:annotations]} annotations in UPD)"
puts "  Imported:       #{summary[:imported_entries]} entry(ies), #{summary[:imported_annotations]} annotation(s)"
puts "  Failed:         #{summary[:failed]}"
puts "  (dry-run, no changes were made)" if options[:dry_run]
puts "=" * 50