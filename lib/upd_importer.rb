# frozen_string_literal: true

# Orchestrates importing shape annotations from an UPD file into an
# existing IDAH dataset, overwriting the per-category annotation on each
# entry.
#
# Per annotation group (entry_id + category):
#   1. If the category is missing from the dataset labeling configuration
#      for the imported shape type, it is added (dataset is patched).
#   2. Any existing annotation on the entry with that same category is
#      deleted.
#   3. A new annotation is created with the shape data read from the UPD
#      file. Mask tile RLE shapes are written as annotation_shape rows.
class UpdImporter
  MASK_SHAPE_TYPE = "idah-image:mask"
  DEFAULT_CATEGORY_COLOR = "#9C1AB2"

  attr_reader :client, :reader, :options

  # @param client  [IdahClient] authenticated client for the IDAH API
  # @param reader  [UpdReader]  reader for the UPD file
  # @param options [Hash]       dataset_id:, input:, shape_type:,
  #                             category:, entry_ids:, dry_run:
  def initialize(client:, reader:, **options)
    @client = client
    @reader = reader
    @options = options
  end

  # Run the full import and return a summary hash.
  def run
    dataset_id = required(:dataset_id)
    input_path = required(:input)

    dataset = client.show_dataset(dataset_id)
    labeling_config = dataset.dig("data", "attributes", "labeling_configuration")
    labeling_config = {} if labeling_config.nil?

    upd_annotations = reader.annotations(input_path)
    @groups = group_annotations(upd_annotations)

    if @groups.empty?
      raise "No #{shape_type} annotation(s) to import. " \
            "Check --shape-type, --category, --entry-ids and the UPD file contents."
    end

    categories_added = ensure_categories!(labeling_config)

    summary = {
      total_annotations: upd_annotations.length,
      groups: @groups.length,
      categories_added: categories_added,
      imported: 0,
      failed: 0,
      skipped: @skipped || 0
    }

    @groups.each do |(entry_id, category), group|
      begin
        summary[:imported] += 1 if import_group(entry_id, category, group)
      rescue StandardError => e
        summary[:failed] += 1
        warn "  ✗ #{entry_id} / #{category} failed: #{e.message}"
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

  def shape_type
    options[:shape_type] || MASK_SHAPE_TYPE
  end

  private

  # Group annotations by [entry_id, category], filtering by shape_type,
  # category and entry_ids. Mask tiles are merged across annotations of the
  # same group; non-mask shapes keep their full shape_args.
  #
  # @return [Hash{Array => Hash}] group key => { tiles: {}, shape_args: {} }
  def group_annotations(upd_annotations)
    groups = {}
    skipped = 0

    upd_annotations.each do |ann|
      unless ann["shape_type"] == shape_type
        skipped += 1
        next
      end

      entry_id = ann["entry_id"]
      if entry_id.nil? || entry_id.to_s.empty?
        skipped += 1
        warn "  ⚠ Skipping annotation #{ann['id']}: no entry_id"
        next
      end

      if options[:entry_ids] && !options[:entry_ids].include?(entry_id)
        next
      end

      category = ann_field(ann, "category")
      if category.nil? || category.to_s.strip.empty?
        skipped += 1
        warn "  ⚠ Skipping annotation #{ann['id']}: no category"
        next
      end

      if options[:category] && category != options[:category]
        next
      end

      shape_args = ann["shape_args"] || {}
      group = (groups[[entry_id, category]] ||= { tiles: {}, shape_args: {} })

      if shape_type == MASK_SHAPE_TYPE
        extract_tiles(shape_args).each { |key, value| group[:tiles][key] = value }
      else
        group[:shape_args] = shape_args
      end
    end

    @skipped = skipped
    groups
  end

  # Read a field from an annotation payload. Newer updcli versions expose
  # `category` at the top level; older ones nest it under `annotation`.
  def ann_field(annotation, key)
    value = annotation[key]
    return value unless value.nil? || (value.respond_to?(:empty?) && value.empty?)

    nested = annotation.dig("annotation", key) || annotation.dig("annotation", key.to_s)
    nested.nil? || nested.empty? ? value : nested
  end

  # Extract the per-tile mask shape rows from an annotation's shape_args.
  # For masks the shape data lives under keys like "tile-{col}x{row}".
  def extract_tiles(shape_args)
    tiles = {}
    (shape_args || {}).each do |key, value|
      next unless key.to_s.start_with?("tile-")
      tiles[key.to_s] = value
    end
    tiles
  end

  # Ensure every imported category is present in the dataset labeling
  # configuration. Patches the dataset once when anything is missing.
  #
  # @return [Array<String>] categories that were added
  def ensure_categories!(labeling_config)
    added = []

    @groups.keys.map(&:last).uniq.sort.each do |category|
      labeling_config, changed = ensure_category!(labeling_config, category)
      added << category if changed
    end

    if added.any?
      if options[:dry_run]
        puts "  [dry-run] would add categor(ies): #{added.join(', ')}"
      else
        puts "Adding missing categor(ies) to labeling configuration: #{added.join(', ')}"
        client.update_dataset_attributes(
          required(:dataset_id),
          { labeling_configuration: labeling_config }
        )
      end
    else
      puts "All categories already present in labeling configuration"
    end

    added
  end

  # Mutate +config+ to include +category+ for the imported shape type.
  # Returns [config, changed].
  def ensure_category!(config, category)
    config = config.dup
    tool_config = config[shape_type]
    tool_config = { "values" => [], "properties" => [], "order" => 1 } if tool_config.nil?
    tool_config = tool_config.dup

    values = (tool_config["values"] || []).map(&:dup)
    return [config, false] if values.any? { |v| v["id"].to_s == category }

    values << {
      "id" => category,
      "label" => category,
      "color" => DEFAULT_CATEGORY_COLOR,
      "text_color" => DEFAULT_CATEGORY_COLOR
    }
    tool_config["values"] = values
    config[shape_type] = tool_config
    [config, true]
  end

  # Overwrite the category annotation for one entry: delete existing
  # annotations with the same category, then create the new annotation.
  #
  # @return [Boolean] true when an annotation was imported
  def import_group(entry_id, category, group)
    existing = client.list_entry_annotations(entry_id)
    matching = (existing["data"] || []).select do |record|
      record.dig("attributes", "category") == category
    end

    if matching.empty?
      puts "  No existing annotation with category '#{category}' to overwrite"
    end

    matching.each do |record|
      if options[:dry_run]
        puts "  [dry-run] would delete existing annotation #{record['id']}"
      else
        print "  Deleting existing annotation #{record['id']}... "
        client.delete_annotation(record["id"])
        puts "deleted"
      end
    end

    return false if options[:dry_run]

    shape_args = group[:shape_args].empty? ? { "points" => [] } : group[:shape_args]
    print "  Creating annotation (category #{category})... "
    response = client.create_annotation(
      entry_id,
      shape_type: shape_type,
      shape_args: shape_args,
      category: category
    )
    annotation_id = response["id"] || response.dig("data", "id")
    raise "Failed to create annotation" unless annotation_id

    puts "created: #{annotation_id}"

    if shape_type == MASK_SHAPE_TYPE
      if group[:tiles].empty?
        puts "  No tile shapes to write (empty mask)"
      else
        puts "  Writing #{group[:tiles].length} tile shape(s)..."
        group[:tiles].each do |tile_key, value|
          print "    #{tile_key}... "
          client.write_shape(annotation_id, tile_key, value)
          puts " done"
        end
      end
    end

    true
  end
end