# frozen_string_literal: true

require_relative "spec_helper"
require "tmpdir"
require "fileutils"
require "open3"

# Main script validation & error-handling tests.
# These run main.rb as a subprocess for scenarios that exit before any
# API calls (option parsing, directory validation, file pairing).
# Full API integration is covered by the unit tests (IdahClient,
# MaskEncoder, RleEncoder).
RSpec.describe "main.rb" do
  let(:script_path) { File.expand_path("../main.rb", __dir__) }
  let(:api_url) { "https://idah.test:8443" }
  let(:api_key) { "test-api-key-12345" }
  let(:project_id) { "proj-123" }

  describe "error handling" do
    context "when required options are missing" do
      it "prints an error and exits non-zero" do
        stdout, stderr, status = Open3.capture3(
          "ruby '#{script_path}' --api-key #{api_key}",
          stdin_data: ""
        )
        expect(status.exitstatus).not_to eq(0)
        expect(stderr + stdout).to match(/ERROR.*required/i)
      end
    end

    context "when dataset directory does not exist" do
      it "prints an error" do
        stdout, stderr, status = Open3.capture3(
          "ruby '#{script_path}' --api-url #{api_url} --api-key #{api_key} " \
          "--project-id #{project_id} --dataset-dir /nonexistent/path " \
          "--mask-category defects",
          stdin_data: ""
        )
        expect(status.exitstatus).not_to eq(0)
        expect(stderr + stdout).to include("does not exist")
      end
    end

    context "when images directory is missing" do
      it "prints an error" do
        empty_dir = Dir.mktmpdir("no_images_")
        FileUtils.mkdir_p(File.join(empty_dir, "masks", "defects"))
        begin
          stdout, stderr, status = Open3.capture3(
            "ruby '#{script_path}' --api-url #{api_url} --api-key #{api_key} " \
            "--project-id #{project_id} --dataset-dir #{empty_dir} " \
            "--mask-category defects",
            stdin_data: ""
          )
          expect(status.exitstatus).not_to eq(0)
          expect(stderr + stdout).to include("does not exist")
        ensure
          FileUtils.rm_rf(empty_dir)
        end
      end
    end

    context "when no image/mask pairs match" do
      it "prints an error" do
        mismatched_dir = Dir.mktmpdir("mismatch_")
        FileUtils.mkdir_p(File.join(mismatched_dir, "images"))
        FileUtils.mkdir_p(File.join(mismatched_dir, "masks", "defects"))
        ChunkyPNG::Image.new(2, 2, ChunkyPNG::Color::WHITE)
          .save(File.join(mismatched_dir, "images", "img_a.png"))
        ChunkyPNG::Image.new(2, 2, ChunkyPNG::Color::BLACK)
          .save(File.join(mismatched_dir, "masks", "defects", "img_b.png"))
        begin
          stdout, stderr, status = Open3.capture3(
            "ruby '#{script_path}' --api-url #{api_url} --api-key #{api_key} " \
            "--project-id #{project_id} --dataset-dir #{mismatched_dir} " \
            "--mask-category defects",
            stdin_data: ""
          )
          expect(status.exitstatus).not_to eq(0)
          expect(stderr + stdout).to include("No image/mask pairs found")
        ensure
          FileUtils.rm_rf(mismatched_dir)
        end
      end
    end
  end

  describe "option parsing" do
    it "prints help with --help, including all options" do
      stdout, _stderr, status = Open3.capture3(
        "ruby '#{script_path}' --help",
        stdin_data: ""
      )
      expect(stdout).to include("Usage:")
      expect(stdout).to include("--dataset-id")
      expect(stdout).to include("--revert-mask")
      expect(stdout).to include("--insecure")
      expect(stdout).to include("--dataset-name")
    end
  end
end