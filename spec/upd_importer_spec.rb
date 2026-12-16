# frozen_string_literal: true

require_relative "spec_helper"
require_relative "../lib/upd_importer"

RSpec.describe UpdImporter do
  let(:client) { double("client") }
  let(:reader) { double("reader") }

  let(:importer) do
    described_class.new(
      client: client,
      reader: reader,
      dataset_id: "ds-123",
      input: "export.upd",
      shape_type: UpdImporter::MASK_SHAPE_TYPE,
      category: nil,
      entry_ids: nil,
      dry_run: false
    )
  end

  let(:mask_annotation) do
    {
      "id" => "9fbf6886-d55d-449c-a73f-1ca6115e7512",
      "entry_id" => "entry-1",
      "shape_type" => "idah-image:mask",
      "shape_args" => {
        "points" => [],
        "tile-10x1" => { "rle" => "CgILBgIFIwcZBR4" },
        "tile-11x1" => { "rle" => "CgILBgIFIwcZBR5" }
      },
      "category" => "join-de-grain",
      "properties" => {},
      "metadata" => {}
    }
  end

  before do
    allow(reader).to receive(:annotations).and_return([mask_annotation])
  end

  describe "labeling configuration" do
    let(:existing_config) do
      { "idah-image:mask" => { "values" => [{ "id" => "phase-delta", "label" => "phase-delta" }] } }
    end

    before do
      allow(client).to receive(:show_dataset).and_return(
        { "data" => { "attributes" => { "labeling_configuration" => existing_config } } }
      )
      allow(client).to receive(:list_entry_annotations).and_return({ "data" => [] })
      allow(client).to receive(:create_annotation).and_return({ "id" => "new-ann" })
      allow(client).to receive(:write_shape)
    end

    it "adds a missing category and patches the dataset once" do
      expect(client).to receive(:update_dataset_attributes).with("ds-123", hash_including(
        labeling_configuration: hash_including(
          "idah-image:mask" => hash_including(
            "values" => array_including(
              hash_including("id" => "join-de-grain", "label" => "join-de-grain", "color" => "#9C1AB2")
            )
          )
        )
      ))

      summary = importer.run

      expect(summary[:categories_added]).to eq(["join-de-grain"])
      expect(client).to have_received(:create_annotation).once
    end

    it "does not patch the dataset when the category already exists" do
      existing_config["idah-image:mask"]["values"] << { "id" => "join-de-grain", "label" => "join-de-grain" }

      expect(client).not_to receive(:update_dataset_attributes)
      summary = importer.run

      expect(summary[:categories_added]).to eq([])
    end

    it "creates the shape tool entry when no labeling configuration exists" do
      allow(client).to receive(:show_dataset).and_return(
        { "data" => { "attributes" => { "labeling_configuration" => nil } } }
      )

      expect(client).to receive(:update_dataset_attributes).with("ds-123", hash_including(
        labeling_configuration: hash_including(
          "idah-image:mask" => hash_including(
            "values" => [hash_including("id" => "join-de-grain")]
          )
        )
      ))

      importer.run
    end
describe "overwrite behavior" do
    before do
      allow(client).to receive(:show_dataset).and_return(
        { "data" => { "attributes" => { "labeling_configuration" => {} } } }
      )
      allow(client).to receive(:update_dataset_attributes)
    end

    it "deletes existing annotations with the same category, keeping others" do
      allow(client).to receive(:list_entry_annotations).and_return(
        {
          "data" => [
            { "id" => "old-same", "attributes" => { "category" => "join-de-grain" } },
            { "id" => "old-other", "attributes" => { "category" => "phase-delta" } }
          ]
        }
      )

      expect(client).to receive(:delete_annotation).with("old-same")
      expect(client).not_to receive(:delete_annotation).with("old-other")

      expect(client).to receive(:create_annotation).with(
        "entry-1",
        shape_type: "idah-image:mask",
        shape_args: { "points" => [] },
        category: "join-de-grain"
      ).and_return({ "id" => "new-ann" })

      summary = importer.run
      expect(summary[:imported]).to eq(1)
    end

    it "writes one shape row per mask tile" do
      allow(client).to receive(:list_entry_annotations).and_return({ "data" => [] })
      allow(client).to receive(:create_annotation).and_return({ "id" => "new-ann" })

      expect(client).to receive(:write_shape).with("new-ann", "tile-10x1", { "rle" => "CgILBgIFIwcZBR4" })
      expect(client).to receive(:write_shape).with("new-ann", "tile-11x1", { "rle" => "CgILBgIFIwcZBR5" })

      summary = importer.run
      expect(summary[:imported]).to eq(1)
    end

    it "merges tiles from multiple annotations of the same entry+category" do
      second = mask_annotation.merge(
        "id" => "another-ann",
        "shape_args" => { "points" => [], "tile-12x1" => { "rle" => "MERGED" } }
      )
      allow(reader).to receive(:annotations).and_return([mask_annotation, second])

      allow(client).to receive(:list_entry_annotations).and_return({ "data" => [] })
      allow(client).to receive(:create_annotation).and_return({ "id" => "new-ann" })

      expect(client).to receive(:write_shape).with("new-ann", "tile-10x1", { "rle" => "CgILBgIFIwcZBR4" })
      expect(client).to receive(:write_shape).with("new-ann", "tile-11x1", { "rle" => "CgILBgIFIwcZBR5" })
      expect(client).to receive(:write_shape).with("new-ann", "tile-12x1", { "rle" => "MERGED" })

      summary = importer.run
      expect(summary[:groups]).to eq(1)
    end

    it "skips non-mask shape types by default" do
      line_annotation = mask_annotation.merge(
        "id" => "line-ann",
        "shape_type" => "idah-image:line",
        "category" => "joint-de-macle"
      )
      allow(reader).to receive(:annotations).and_return([mask_annotation, line_annotation])
      allow(client).to receive(:list_entry_annotations).and_return({ "data" => [] })

      expect(client).not_to receive(:create_annotation).with(
        "entry-1",
        a_hash_including(category: "joint-de-macle")
      )
      importer.run
    end

    it "filters by --category and --entry-ids" do
      filtered = described_class.new(
        client: client,
        reader: reader,
        dataset_id: "ds-123",
        input: "export.upd",
        category: "other-category",
        entry_ids: ["other-entry"]
      )

      allow(client).to receive(:show_dataset).and_return(
        { "data" => { "attributes" => { "labeling_configuration" => {} } } }
      )

      expect(client).not_to receive(:create_annotation)
      expect { filtered.run }.to raise_error(/no idah-image:mask annotation/i)
    end
  end

  describe "dry-run mode" do
    let(:dry_importer) do
      described_class.new(
        client: client,
        reader: reader,
        dataset_id: "ds-123",
        input: "export.upd",
        dry_run: true
      )
    end

    it "inspects the API but performs no mutations" do
      allow(client).to receive(:show_dataset).and_return(
        { "data" => { "attributes" => { "labeling_configuration" => {} } } }
      )
      allow(client).to receive(:list_entry_annotations).and_return(
        { "data" => [{ "id" => "old-ann", "attributes" => { "category" => "join-de-grain" } }] }
      )

      expect(client).not_to receive(:update_dataset_attributes)
      expect(client).not_to receive(:delete_annotation)
      expect(client).not_to receive(:create_annotation)
      expect(client).not_to receive(:write_shape)

      summary = dry_importer.run
      expect(summary[:imported]).to eq(0)
    end
  end
end
  end