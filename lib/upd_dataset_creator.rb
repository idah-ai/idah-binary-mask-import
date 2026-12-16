# frozen_string_literal: true

require "json"
require "tmpdir"
require "securerandom"

# Creates a brand-new IDAH dataset from an UPD export file and imports
# one entry per entry that has annotations in the UPD file.
#
# Flow per run:
#   1. Read the UPD dataset metadata (name, labeling configuration).
#   2. Create the new dataset with the source labeling configuration.
#   3. For each entry that has annotations in the UPD file:
#      a. Extract its media file from the UPD archive (updcli media extract).
#      b. Upload the media to the IDAH media service (fresh resource key).
#      c. Create the entry in the new dataset.
#      d. Recreate every annotation (mask tiles as shape rows, other shapes
#         via shape_args) on the new entry.
class UpdDatasetCreator
  MASK_SHAPE_TYPE = "idah-image:mask"
  DEFAULT_CATEGORY_COLOR = "#9C1AB2"

  attr_reader :client, :reader, :options

  # @param client  [IdahClient] authenticated client for the IDAH API
  # @param reader  [UpdReader]  reader for the UPD file
  # @param options [Hash]       project_id:, input:, dataset_name:,
  #                             entry_ids:, dry_run:
  def initialize(client:, reader:, **options)
    @client = client
    @reader = reader
    @options = options
  end

  # Run the full dataset creation + import and return a summary hash.
  def run
    project_id = required(:project_id)
    input_path = required(:input)

    base_dataset = reader.datasets(input_path).first
    upd_annotations = reader.annotations(input_path)

    entries = group_by_entry(upd_annotations)
    if entries.empty?
      raise "No annotations found in the UPD file"
    end

    if options[:entry_ids]
      entries = entries.select { |entry_id, _| options[:entry_ids].include?(entry_id) }
      if entries.empty?
        raise "None of the requested --entry-ids have annotations in the UPD file"
      end
    end

    labeling_config = labeling_configuration(base_dataset, upd_annotations)
    dataset_name = options[:dataset_name] || base_dataset&.dig("name") || "Imported Dataset"

    summary = {
      source_dataset: base_dataset&.dig("id"),
      dataset_name: dataset_name,
      entries: entries.length,
      annotations: entries.values.sum(&:length),
      imported_entries: 0,
      imported_annotations: 0,
      failed: 0
    }

    puts "\nCreating dataset '#{dataset_name}'..."
    if options[:dry_run]
      puts "  [dry-run] would create dataset with #{labeling_config.length} labeling tool(s)"
    else
      dataset_response = client.create_dataset(
        project_id,
        dataset_name,
        labeling_configuration: labeling_config
      )
      dataset_id = dataset_response.dig("data", "id")
      raise "Failed to create dataset" unless dataset_id

      summary[:dataset_id] = dataset_id
      puts "Dataset created: #{dataset_id}"
    end

    Dir.mktmpdir("upd_media_") do |media_dir|
      entries.each do |entry_id, annotations|
        begin
          import_entry(project_id, dataset_id, input_path, entry_id, annotations, media_dir)
          summary[:imported_entries] += 1
          summary[:imported_annotations] += annotations.length
        rescue StandardError => e
          summary[:failed] += 1
          warn "  ✗ entry #{entry_id} failed: #{e.message}"
          warn "    #{e.backtrace&.first(3)&.join("\n    ")}"
        end
      end
    end

    summary
  end

  # Read a required option or raise.
  def required(key)
    value = options[key]
    return value if value && !value.to_s.empty?

    raise "Missing required option: #{key}"
  end

  private
# Group annotations by entry_id.
  #
  # @param upd_annotations [Array<Hash>] annotation payloads from the UPD file
  # @return [Hash{String => Array<Hash>}] entry_id => annotations
  def group_by_entry(upd_annotations)
    entries = {}
    upd_annotations.each do |ann|
      entry_id = ann["entry_id"]
      next if entry_id.nil? || entry_id.to_s.empty?

      (entries[entry_id] ||= []) << ann
    end
    entries
  end

  # Build the labeling_configuration for the new dataset.
  #
  # Prefers the source UPD dataset's `Labeling-Configuration` (keeps labels
  # and colors). Falls back to building a minimal config from the categories
  # found in the annotations.
  def labeling_configuration(base_dataset, upd_annotations)
    from_dataset = labeling_config_from_dataset(base_dataset)
    return from_dataset if from_dataset&.any?

    build_config_from_annotations(upd_annotations)
  end

  # Parse the Labeling-Configuration out of a dataset payload coming from
  # `updcli dataset list` (metadata is a JSON string).
  def labeling_config_from_dataset(dataset)
    return nil unless dataset

    metadata = dataset["metadata"]
    data = metadata.is_a?(String) ? JSON.parse(metadata) : (metadata || {})
    data["Labeling-Configuration"]
  rescue JSON::ParserError
    nil
  end

  # Minimal labeling_configuration derived from the annotation categories.
  def build_config_from_annotations(upd_annotations)
    values_by_tool = {}
    upd_annotations.each do |ann|
      category = ann["category"] || ann.dig("annotation", "category")
      next if category.nil? || category.to_s.strip.empty?

      tool = ann["shape_type"]
      values_by_tool[tool] ||= []
      next if values_by_tool[tool].any? { |v| v["id"] == category }

      values_by_tool[tool] << {
        "id" => category,
        "label" => category,
        "color" => DEFAULT_CATEGORY_COLOR,
        "text_color" => DEFAULT_CATEGORY_COLOR
      }
    end

    values_by_tool.each_with_index.each_with_object({}) do |((tool, values), idx), config|
      config[tool] = { "values" => values, "properties" => [], "order" => idx }
    end
  end

  # Extract + upload the entry's media, create the entry, then recreate all
  # of its annotations.
  def import_entry(project_id, dataset_id, input_path, entry_id, annotations, media_dir)
    meta = reader.show_entry(input_path, entry_id)
    entry_name = meta&.dig("metadata", "Name") || entry_id
    media_id = meta&.dig("metadata", "Resource") || media_from_url(meta)

    puts "\n--- entry #{entry_id} (#{entry_name}) ---"

    resource_key = nil
    if media_id && !options[:dry_run]
      media_path = File.join(media_dir, File.basename(media_id.to_s))
      puts "  Extracting media #{media_id}..."
      reader.extract_media(input_path, media_id, media_path)
      raise "Failed to extract media #{media_id}" unless File.exist?(media_path)

      resource_key = new_resource_key(media_id)
      puts "  Uploading media (#{resource_key})..."
      client.upload_media(media_path, project_id, resource: resource_key, modality: "idah-image")
    end

    if options[:dry_run]
      puts "  [dry-run] would upload media and create entry '#{entry_name}'"
      annotations.each do |ann|
        puts "  [dry-run] would create #{ann['shape_type']} annotation (category #{ann['category']})"
      end
      return
    end

    puts "  Creating entry '#{entry_name}'..."
    entry_response = client.create_entry(dataset_id, name: entry_name, resource: resource_key)
    new_entry_id = entry_response.dig("data", "id")
    raise "Failed to create entry" unless new_entry_id

    puts "  Entry created: #{new_entry_id}"

    annotations.each do |ann|
      create_annotation(new_entry_id, ann)
    end
  end

  # Create a single annotation (and its mask tile shapes) on an entry.
  def create_annotation(entry_id, ann)
    shape_type = ann["shape_type"]
    category = ann["category"] || ann.dig("annotation", "category")
    raise "Annotation has no category" if category.nil? || category.to_s.strip.empty?

    shape_args = ann["shape_args"] || {}

    if shape_type == MASK_SHAPE_TYPE
      response = client.create_annotation(
        entry_id,
        shape_type: shape_type,
        shape_args: { "points" => [] },
        category: category
      )
      annotation_id = annotation_id_from(response)
      raise "Failed to create mask annotation" unless annotation_id

      tiles = extract_tiles(shape_args)
      tiles.each { |key, value| client.write_shape(annotation_id, key, value) }
      puts "    ✓ mask annotation (#{category}), #{tiles.length} tile(s)"
    else
      response = client.create_annotation(
        entry_id,
        shape_type: shape_type,
        shape_args: shape_args,
        category: category
      )
      annotation_id = annotation_id_from(response)
      raise "Failed to create #{shape_type} annotation" unless annotation_id

      puts "    ✓ #{shape_type} annotation (#{category})"
    end
  end

  def annotation_id_from(response)
    response["id"] || response.dig("data", "id")
  end

  # Extract the per-tile mask shape rows from an annotation's shape_args.
  def extract_tiles(shape_args)
    tiles = {}
    (shape_args || {}).each do |key, value|
      next unless key.to_s.start_with?("tile-")
      tiles[key.to_s] = value
    end
    tiles
  end

  # Derive the media id from an entry payload (media_url like "local:<id>").
  def media_from_url(meta)
    url = meta && meta["media_url"]
    return nil unless url.is_a?(String) && url.start_with?("local:")

    url.split(":", 2).last
  end

  # Fresh resource key in the IDAH frontend format: 16 hex chars + extension.
  def new_resource_key(original_key)
    ext = File.extname(original_key.to_s).downcase
    ext = ".tif" if ext.empty?

    "#{SecureRandom.uuid.delete('-')[0, 16]}#{ext}"
  end
end