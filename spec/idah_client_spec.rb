# frozen_string_literal: true

require_relative "spec_helper"
require "tempfile"

RSpec.describe IdahClient do
  let(:api_url) { "https://idah.test:8443" }
  let(:api_key) { "test-api-key-12345" }
  let(:client) { described_class.new(api_url: api_url, api_key: api_key, insecure: false) }

  before do
    # Stub authentication
    stub_request(:post, "#{api_url}/api/v1/iam/auth/api/login")
      .to_return(
        status: 200,
        body: { meta: { token: "test-jwt-token" } }.to_json,
        headers: { "Content-Type" => "application/json" }
      )
  end

  describe "#initialize" do
    it "stores api_url, api_key, and insecure flag" do
      expect(client.instance_variable_get(:@api_url)).to eq(api_url)
      expect(client.instance_variable_get(:@api_key)).to eq(api_key)
      expect(client.instance_variable_get(:@insecure)).to be false
    end

    it "defaults token to nil" do
      expect(client.instance_variable_get(:@token)).to be_nil
    end
  end

  describe "#authenticate!" do
    it "exchanges the API key for a JWT token" do
      token = client.authenticate!
      expect(token).to eq("test-jwt-token")
      expect(client.instance_variable_get(:@token)).to eq("test-jwt-token")
    end

    it "raises on non-200 response" do
      stub_request(:post, "#{api_url}/api/v1/iam/auth/api/login")
        .to_return(status: 401, body: { error: "unauthorized" }.to_json, headers: { "Content-Type" => "application/json" })

      expect { client.authenticate! }.to raise_error(/Authentication failed/)
    end

    it "raises when token is missing from response" do
      stub_request(:post, "#{api_url}/api/v1/iam/auth/api/login")
        .to_return(status: 200, body: { meta: {} }.to_json, headers: { "Content-Type" => "application/json" })

      expect { client.authenticate! }.to raise_error(/no token/)
    end

    it "sends the correct payload" do
      client.authenticate!
      expect(
        a_request(:post, "#{api_url}/api/v1/iam/auth/api/login")
        .with { |req| JSON.parse(req.body)["api_key"] == api_key }
      ).to have_been_made.once
    end
  end

  describe "#create_dataset" do
    before { client.authenticate! }

    let(:project_id) { "proj-123" }
    let(:dataset_name) { "Test Dataset" }

    it "sends a POST to /api/v1/dataset/datasets" do
      stub_request(:post, "#{api_url}/api/v1/dataset/datasets")
        .to_return(
          status: 200,
          body: { data: { id: "ds-123", type: "dataset:datasets" } }.to_json,
          headers: { "Content-Type" => "application/vnd.api+json" }
        )

      response = client.create_dataset(project_id, dataset_name)
      expect(response.dig("data", "id")).to eq("ds-123")
    end

    it "includes labeling_configuration when provided" do
      stub_request(:post, "#{api_url}/api/v1/dataset/datasets")
        .to_return(
          status: 200,
          body: { data: { id: "ds-123" } }.to_json,
          headers: { "Content-Type" => "application/vnd.api+json" }
        )

      config = { "idah-image:mask" => { values: [{ id: "defects", label: "Defects", color: "#FF0000", text_color: "#FF0000" }], properties: [], order: 1 } }
      response = client.create_dataset(project_id, dataset_name, labeling_configuration: config)
      expect(response.dig("data", "id")).to eq("ds-123")
    end
  end

  describe "#create_entry" do
    before { client.authenticate! }

    it "sends a POST to /api/v1/dataset/entries" do
      stub_request(:post, "#{api_url}/api/v1/dataset/entries")
        .to_return(
          status: 200,
          body: { data: { id: "entry-456", type: "dataset:entries" } }.to_json,
          headers: { "Content-Type" => "application/vnd.api+json" }
        )

      response = client.create_entry("ds-123", name: "test-image", resource: "abc123.jpg")
      expect(response.dig("data", "id")).to eq("entry-456")
    end
  end

  describe "#upload_media" do
    before { client.authenticate! }

    it "sends a multipart POST to /api/v1/media/medias/files/:resource" do
      stub_request(:post, "#{api_url}/api/v1/media/medias/files/test.jpg")
        .to_return(status: 200, body: {}.to_json, headers: { "Content-Type" => "application/json" })

      # Use a tempfile for the upload
      Tempfile.open(%w[test .jpg]) do |f|
        f.write("fake-image-data")
        f.rewind
        response = client.upload_media(f.path, "proj-123", resource: "test.jpg")
        expect(response).to eq({})
      end
    end
  end

  describe "#create_annotation" do
    before { client.authenticate! }

    it "sends a JSON-RPC request" do
      stub_request(:post, "#{api_url}/api/v1/dataset/annotations/_rpc")
        .to_return(
          status: 200,
          body: { result: { id: "ann-789" } }.to_json,
          headers: { "Content-Type" => "application/json" }
        )

      result = client.create_annotation("entry-456", shape_type: "idah-image:mask", shape_args: { points: [] }, category: "defects")
      expect(result["id"]).to eq("ann-789")
    end
  end

  describe "#write_shape" do
    before { client.authenticate! }

    it "sends a JSON-RPC request" do
      stub_request(:post, "#{api_url}/api/v1/dataset/annotations/_rpc")
        .to_return(
          status: 200,
          body: { result: { status: "ok" } }.to_json,
          headers: { "Content-Type" => "application/json" }
        )

      result = client.write_shape("ann-789", "tile-0x0", { rle: "base64data" })
      expect(result["status"]).to eq("ok")
    end
  end

  describe "#show_dataset" do
    before { client.authenticate! }

    it "sends a GET to /api/v1/dataset/datasets/:id" do
      stub_request(:get, "#{api_url}/api/v1/dataset/datasets/ds-123")
        .to_return(
          status: 200,
          body: { data: { id: "ds-123", attributes: { labeling_configuration: { "idah-image:mask" => { values: [] } } } } }.to_json,
          headers: { "Content-Type" => "application/vnd.api+json" }
        )

      response = client.show_dataset("ds-123")
      expect(response.dig("data", "id")).to eq("ds-123")
      expect(response.dig("data", "attributes", "labeling_configuration")).to have_key("idah-image:mask")
    end
  end

  describe "#update_dataset_attributes" do
    before { client.authenticate! }

    it "sends a PATCH with the JSON:API payload" do
      stub_request(:patch, "#{api_url}/api/v1/dataset/datasets/ds-123")
        .with { |req| JSON.parse(req.body).dig("data", "attributes").key?("labeling_configuration") }
        .to_return(
          status: 200,
          body: { data: { id: "ds-123" } }.to_json,
          headers: { "Content-Type" => "application/vnd.api+json" }
        )

      response = client.update_dataset_attributes("ds-123", labeling_configuration: { "idah-image:mask" => {} })
      expect(response.dig("data", "id")).to eq("ds-123")
    end
  end

  describe "#list_entry_annotations" do
    before { client.authenticate! }

    it "sends a GET to /api/v1/dataset/annotations with the entry filter" do
      stub_request(:get, /annotations\?.*filter/)
        .to_return(
          status: 200,
          body: { data: [{ id: "ann-1", attributes: { category: "join-de-grain" } }] }.to_json,
          headers: { "Content-Type" => "application/vnd.api+json" }
        )

      response = client.list_entry_annotations("entry-456")
      expect(response["data"].first["id"]).to eq("ann-1")

      expect(
        a_request(:get, %r{annotations\?.*filter%5Bentry_id%5D=entry-456}i)
        .with { |req| req.uri.query.include?("filter%5Bdeleted%5D=false") }
      ).to have_been_made.once
    end
  end

  describe "#delete_annotation" do
    before { client.authenticate! }

    it "sends a JSON-RPC delete request" do
      stub_request(:post, "#{api_url}/api/v1/dataset/annotations/_rpc")
        .with { |req| JSON.parse(req.body).dig("params") == { "id" => "ann-789" } }
        .to_return(
          status: 200,
          body: { result: { id: "ann-789", deleted_at: "2026-10-13 00:00:00 UTC" } }.to_json,
          headers: { "Content-Type" => "application/json" }
        )

      result = client.delete_annotation("ann-789")
      expect(result["deleted_at"]).to eq("2026-10-13 00:00:00 UTC")
    end
  end

  describe "authentication required for API calls" do
    it "raises if create_dataset is called before authenticate!" do
      unauthed_client = described_class.new(api_url: api_url, api_key: api_key)
      expect { unauthed_client.create_dataset("p", "n") }.to raise_error(/Not authenticated/)
    end
  end
end