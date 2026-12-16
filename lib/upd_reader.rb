# frozen_string_literal: true

require "json"
require "shellwords"

# Reads annotations and entries out of an UPD (Universal Plugin Data) file
# using the `updcli` CLI tool that ships with the IDAH repository.
#
# updcli prints its output with a log prefix and a multi-line JSON payload, e.g.:
#
#   2026-10-13T05:45:21.457566Z   INFO - annotation.list: {"id":"...","entry_id":"...",
#   "shape_type":"idah-image:mask",
#   "shape_args":{"points":[],"tile-10x1":{"rle":"..."}},
#   "category":"join-de-grain","properties":{},
#   "metadata":{"Created-By":"...","Created-At":"...","Updated-At":"..."}}
#
# Every method locates the JSON object(s) embedded in the log output,
# regardless of the exact timestamp/whitespace produced by the tool.
class UpdReader
  def initialize(cli_path: "updcli")
    @cli_path = cli_path
  end

  # List every annotation present in the UPD file, with its full payload
  # (id, entry_id, shape_type, shape_args, category, properties, metadata).
  #
  # @param upd_file [String] path to the .upd file
  # @return [Array<Hash>] annotation hashes
  def annotations(upd_file)
    output = run_cmd("#{@cli_path} --input #{Shellwords.escape(upd_file)} annotation list")
    extract_json_objects(output)
  end

  # Show a single annotation's full data (fallback for cli builds whose
  # `list` output omits shape_args).
  #
  # @return [Hash, nil] parsed JSON or nil when it could not be extracted
  def show_annotation(upd_file, annotation_id)
    output = run_cmd("#{@cli_path} --input #{Shellwords.escape(upd_file)} annotation show --id #{Shellwords.escape(annotation_id)}")
    extract_json_objects(output).first
  end

  # Show a single entry's full data (used for name/dimension metadata).
  #
  # @return [Hash, nil] parsed JSON or nil when it could not be extracted
  def show_entry(upd_file, entry_id)
    output = run_cmd("#{@cli_path} --input #{Shellwords.escape(upd_file)} entry show --id #{Shellwords.escape(entry_id)}")
    extract_json_objects(output).first
  end

  # List every dataset present in the UPD file, with its full payload.
  # The `metadata` field is a JSON string containing the labeling
  # configuration, workflow configuration, counts, etc.
  #
  # @param upd_file [String] path to the .upd file
  # @return [Array<Hash>] dataset hashes
  def datasets(upd_file)
    output = run_cmd("#{@cli_path} --input #{Shellwords.escape(upd_file)} dataset list")
    extract_json_objects(output)
  end

  # Extract a media file from the UPD archive to +output_path+.
  #
  # @param upd_file    [String] path to the .upd file
  # @param media_id    [String] media id (resource key) inside the UPD
  # @param output_path [String] destination file path
  # @return [Boolean] true when the file was written
  def extract_media(upd_file, media_id, output_path)
    run_cmd("#{@cli_path} --input #{Shellwords.escape(upd_file)} media extract --id #{Shellwords.escape(media_id)} --output #{Shellwords.escape(output_path)}")
    File.exist?(output_path)
  end

  private

  # Run a shell command and return captured stdout+stderr.
  def run_cmd(cmd)
    output = `#{cmd} 2>&1`
    raise "updcli command failed:\n  #{cmd}\n#{output}" unless $?.success?
    output
  end

  # Extract every top-level JSON object from updcli output.
  #
  # The payload may be spread across multiple lines and may contain braces
  # (or quotes) inside string values, so we scan brace-by-brace while
  # tracking string state instead of relying on regexes or line prefixes.
  #
  # @return [Array<Hash>] parsed JSON objects found in the output
  def extract_json_objects(output)
    results = []
    text = output.to_s
    len = text.length
    idx = 0

    while idx < len
      start = text.index("{", idx)
      break unless start

      depth = 0
      in_string = false
      escaped = false
      i = start

      while i < len
        char = text[i]

        if in_string
          if escaped
            escaped = false
          elsif char == "\\"
            escaped = true
          elsif char == '"'
            in_string = false
          end
        else
          case char
          when "{"
            depth += 1
          when "}"
            depth -= 1
            if depth.zero?
              json_str = text[start..i]
              begin
                results << JSON.parse(json_str)
              rescue JSON::ParserError
                # skip malformed objects
              end
              idx = i + 1
              break
            end
          when '"'
            in_string = true
          end
        end
        i += 1
      end

      # No closing brace found — stop scanning.
      break if i >= len
    end

    results
  end
end