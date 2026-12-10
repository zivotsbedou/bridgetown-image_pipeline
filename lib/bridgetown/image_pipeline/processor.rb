# frozen_string_literal: true

module Bridgetown
  module ImagePipeline
    class Processor
      attr_reader :runtime

      def initialize(config:, derivative_root:, package_json_path:)
        @config = config
        @derivative_root = derivative_root
        @runtime = SharpRuntime.new(package_json_path: package_json_path)
      end

      def metadata_batch(paths)
        @runtime.metadata(paths).to_h.transform_values { |metadata| symbolize(metadata) }
      end

      def process_batch(jobs)
        symbolize(@runtime.process(jobs.map { |job| process_request(**job) }))
      end

      private

      def process_request(source_path:, source_id:, preset_name:, preset:, metadata:, digest: nil)
        {
          sourcePath: source_path,
          sourceId: source_id,
          digest: digest,
          presetName: preset_name.to_s,
          preset: preset,
          metadata: metadata,
          formats: @config.formats_for(preset_name),
          outputDir: @config.output_dir,
          derivativeRoot: @derivative_root,
          quality: @config.quality
        }
      end

      def symbolize(object)
        case object
        when Hash
          object.each_with_object({}) { |(key, value), result| result[key.to_sym] = symbolize(value) }
        when Array
          object.map { |value| symbolize(value) }
        when String
          %w[avif webp jpeg jpg png].include?(object) ? object.to_sym : object
        else
          object
        end
      end
    end
  end
end
