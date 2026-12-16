#!/usr/bin/env ruby
# frozen_string_literal: true

# IDAH Entry Import Script
#
# Uploads all images from a folder and creates entries in the specified
# dataset on the IDAH instance.
#
# Workflow (per image):
#   1. Upload image to media service (generates a resource key)
#   2. Create entry in the dataset using that resource key
#
# Usage:
#   ruby import_entries.rb \
#     --api-url https://idah.localhost:8443/ \
#     --api-key YOUR_API_KEY \
#     --project-id PROJECT_ID \
#     --dataset-id DATASET_ID \
#     --images-dir /path/to/images/folder \
#     [--dry-run] \
#     [--insecure]

require "optparse"
require "fileutils"
require "securerandom"
require_relative "../lib/idah_client"

SUPPORTED_IMAGE_EXTENSIONS = %w[.png .jpg .jpeg .tif .tiff].freeze

options = {
  api_url: "https://idah.localhost:8443/",
  api_key: nil,
  project_id: nil,
  dataset_id: nil,
  images_dir: nil,
  dry_run: false,
  insecure: false
}

OptionParser.new do |opts|
  opts.banner = "Usage: ruby import_entries.rb [options]"

  opts.on("--api-url URL", "IDAH API base URL (default: #{options[:api_url]})") do |v|
    options[:api_url] = v
  end

  opts.on("--api-key KEY", "API key for authentication") do |v|
    options[:api_key] = v
  end

  opts.on("--project-id ID", "Target project ID (required)") do |v|
    options[:project_id] = v
  end

  opts.on("--dataset-id ID", "Target dataset ID (required)") do |v|
    options[:dataset_id] = v
  end

  opts.on("--images-dir DIR", "Directory containing the image files to import (required)") do |v|
    options[:images_dir] = v
  end

  opts.on("--dry-run", "Scan and list images without uploading or creating entries") do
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

# ── Validate required options ──────────────────────────────────────────────

%w[api_key project_id dataset_id images_dir].each do |key|
  if options[key.to_sym].nil? || options[key.to_sym].to_s.strip.empty?
    abort "ERROR: --#{key.tr("_", "-")} is required"
  end
end

images_dir = options[:images_dir]
unless Dir.exist?(images_dir)
  abort "ERROR: Images directory not found: #{images_dir}"
end

# ── Discover image files ──────────────────────────────────────────────────

image_files = Dir.children(images_dir)
                 .select { |f| SUPPORTED_IMAGE_EXTENSIONS.include?(File.extname(f).downcase) }
                 .map    { |f| File.join(images_dir, f) }
                 .sort

if image_files.empty?
  abort "ERROR: No supported images found in #{images_dir} (#{SUPPORTED_IMAGE_EXTENSIONS.join(", ")})"
end

puts "Found #{image_files.length} image(s) in #{images_dir}"
image_files.each { |f| puts "  - #{File.basename(f)}" }

if options[:dry_run]
  puts "\nDry-run mode enabled. No uploads or entries were created."
  puts "Omit --dry-run to proceed with the import."
  exit 0
end

# ── Authenticate with IDAH ─────────────────────────────────────────────────

client = IdahClient.new(
  api_url:   options[:api_url],
  api_key:   options[:api_key],
  insecure:  options[:insecure]
)

puts "\nAuthenticating…"
client.authenticate!
puts "Authenticated OK"
puts "Project ID: #{options[:project_id]}"
puts "Dataset ID: #{options[:dataset_id]}"
puts ""

# ── Process each image ─────────────────────────────────────────────────────

success_count = 0
error_count   = 0

image_files.each_with_index do |image_path, idx|
  filename   = File.basename(image_path)
  name_stem  = File.basename(image_path, File.extname(image_path))

  puts "--- [#{idx + 1}/#{image_files.length}] #{filename} ---"

  begin
    # 1. Upload image to media service
    #    Resource key pattern matches the frontend:
    #      crypto.randomUUID().replace(/-/g, "").substring(0, 16)
    file_ext     = File.extname(image_path).downcase
    resource_key = "#{SecureRandom.uuid.delete("-")[0, 16]}#{file_ext}"

    puts "  Uploading image..."
    client.upload_media(
      image_path,
      options[:project_id],
      resource: resource_key,
      modality: "idah-image"
    )
    puts "  Image uploaded (resource: #{resource_key})"

    # 2. Create entry using the media's resource key
    puts "  Creating entry..."
    entry_response = client.create_entry(
      options[:dataset_id],
      name: name_stem,
      resource: resource_key
    )
    entry_id = entry_response.dig("data", "id")
    raise "Failed to create entry" unless entry_id
    puts "  Entry created: #{entry_id}"
    puts "  ✓ #{filename} imported successfully"

    success_count += 1

  rescue StandardError => e
    error_count += 1
    warn "  ✗ #{filename} failed: #{e.message}"
    warn "    #{e.backtrace&.first(3)&.join("\n    ")}"
  end
end

# ── Summary ────────────────────────────────────────────────────────────────

puts "\n" + "=" * 55
puts "Import complete"
puts "  Total:      #{image_files.length}"
puts "  Successful: #{success_count}"
puts "  Failed:     #{error_count}"
puts "=" * 55