# frozen_string_literal: true

require_relative "spec_helper"
require_relative "../lib/upd_reader"

RSpec.describe UpdReader do
  subject(:reader) { described_class.new(cli_path: "/tmp/updcli") }

  describe "private #extract_json_objects" do
    it "extracts JSON payloads from log-prefixed output" do
      output = <<~LOG
        2026-10-13T05:45:21.457566Z   INFO - annotation.list: {"id":"9fbf6886-d55d-449c-a73f-1ca6115e7512","entry_id":"01a0cded-a0e0-7596-9f54-c9f866bc3215",
        "shape_type":"idah-image:mask",
        "shape_args":{"points":[],"tile-10x1":{"rle":"CgIL"}},
        "category":"join-de-grain","properties":{},
        "metadata":{"Created-By":"api@test","Created-At":"2026-09-23 11:01:43 +0000"}}
      LOG

      objects = reader.send(:extract_json_objects, output)
      expect(objects.length).to eq(1)

      ann = objects.first
      expect(ann["id"]).to eq("9fbf6886-d55d-449c-a73f-1ca6115e7512")
      expect(ann["entry_id"]).to eq("01a0cded-a0e0-7596-9f54-c9f866bc3215")
      expect(ann["shape_type"]).to eq("idah-image:mask")
      expect(ann["category"]).to eq("join-de-grain")
      expect(ann["shape_args"]["points"]).to eq([])
      expect(ann["shape_args"]["tile-10x1"]["rle"]).to eq("CgIL")
    end

    it "handles braces inside JSON string values" do
      output = 'INFO - annotation.show: {"id":"a","category":"join-de-grain","metadata":{"Note":"looks like {this}"}}'
      objects = reader.send(:extract_json_objects, output)
      expect(objects.first["metadata"]["Note"]).to eq("looks like {this}")
    end

    it "extracts multiple JSON objects from a multi-line list" do
      output = <<~LOG
        2026-10-13T05:45:21.457566Z   INFO - annotation.list: {"id":"a1","entry_id":"e1","shape_type":"idah-image:mask","category":"cat-a"}
        2026-10-13T05:45:21.456513Z   INFO - annotation.list: {"id":"b2","entry_id":"e2","shape_type":"idah-image:line",
        "shape_args":{"points":[[0.5,0.5],[0.6,0.6]]},"category":"cat-b"}
      LOG

      objects = reader.send(:extract_json_objects, output)
      expect(objects.map { |o| o["id"] }).to eq(%w[a1 b2])
    end

    it "returns an empty array when no JSON is present" do
      expect(reader.send(:extract_json_objects, "updcli: no entries found\n")).to eq([])
    end
  end

  describe "#annotations" do
    it "returns the parsed annotation payloads from `annotation list`" do
      allow(reader).to receive(:run_cmd) do |cmd|
        expect(cmd).to include("annotation list")
        <<~LOG
          2026-10-13T05:45:21.457566Z   INFO - annotation.list: {"id":"a1","entry_id":"e1","shape_type":"idah-image:mask","category":"cat-a"}
        LOG
      end

      result = reader.annotations("export.upd")
      expect(result.length).to eq(1)
      expect(result.first["id"]).to eq("a1")
    end

    it "raises when the updcli command fails" do
      allow(reader).to receive(:run_cmd).and_raise("updcli command failed")
      expect { reader.annotations("export.upd") }.to raise_error(/updcli command failed/)
    end
  end

  describe "#show_annotation" do
    it "returns the first JSON object from the output" do
      allow(reader).to receive(:run_cmd) do |cmd|
        expect(cmd).to include("annotation show")
        '2026-... INFO - annotation.show: {"id":"a1","shape_type":"idah-image:mask"}'
      end

      result = reader.show_annotation("export.upd", "a1")
      expect(result["id"]).to eq("a1")
    end

    it "returns nil when nothing can be parsed" do
      allow(reader).to receive(:run_cmd).and_return("no annotation found")
      expect(reader.show_annotation("export.upd", "missing")).to be_nil
    end
  end
end