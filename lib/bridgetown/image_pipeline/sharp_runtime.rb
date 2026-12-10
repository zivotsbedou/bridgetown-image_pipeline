# frozen_string_literal: true

require "bundlebun"
require "execjs"

module Bridgetown
  module ImagePipeline
    class SharpRuntime
      RUNTIME = ExecJS::ExternalRuntime.new(
        name: "BundleBun Sharp runtime",
        command: [Bundlebun::Runner.binstub_or_binary_path],
        runner_path: File.expand_path("bun_execjs_runner.js", __dir__),
        encoding: "UTF-8"
      )

      attr_reader :metadata_calls, :process_calls, :last_process_job_count, :toolchain

      SOURCE = <<~JAVASCRIPT
        const { createRequire } = require("node:module");
        const fs = require("node:fs/promises");
        const path = require("node:path");

        function sharpFor(request) {
          return createRequire(request.packageJsonPath)("sharp");
        }

        function outputFormat(format) {
          return format === "jpg" ? "jpeg" : format;
        }

        function outputExtension(format) {
          return format === "jpeg" ? "jpg" : format;
        }

        // Same as Ruby's (height * width / sourceWidth).round(half: :even).
        function proportionalHeight(width, sourceWidth, sourceHeight) {
          const exact = sourceHeight * width / sourceWidth;
          const floor = Math.floor(exact);
          const diff = exact - floor;
          if (diff > 0.5) return floor + 1;
          if (diff < 0.5) return floor;
          return floor % 2 === 0 ? floor : floor + 1;
        }

        function formatOptions(format, quality) {
          return quality ? { quality } : {};
        }

        async function processImage(request) {
          const sharp = sharpFor(request);
          const sourceWidth = request.metadata.width;
          const sourceHeight = request.metadata.height;
          const originalFormat = outputFormat(request.metadata.format);
          const formats = [...new Set([
            ...request.formats.map(outputFormat),
            ...(request.preset.original_format === false ? [] : [originalFormat])
          ])];
          const requested = request.preset.fit === "limit"
            ? request.preset.widths.map((width) => [width, null])
            : request.preset.sizes;
          const variants = [];

          for (const [width, height] of requested) {
            if (width > sourceWidth || (height && height > sourceHeight)) continue;

            for (const format of formats) {
              const label = height ? `${width}x${height}` : `${width}w`;
              const relativePath = path.posix.join(
                "/",
                request.outputDir,
                ...(request.digest ? ["digests", request.digest] : []),
                request.sourceId,
                request.presetName,
                `${label}.${outputExtension(format)}`
              );
              const absolutePath = path.join(request.derivativeRoot, relativePath.slice(1));
              await fs.mkdir(path.dirname(absolutePath), { recursive: true });

              let operation = sharp(request.sourcePath).rotate();
              operation = height
                ? operation.resize(width, height, {
                    fit: "cover",
                    position: "centre",
                    withoutEnlargement: true
                  })
                : operation.resize(width, proportionalHeight(width, sourceWidth, sourceHeight), {
                    // The height is the one Ruby predicted. libvips rounds
                    // its own way after shrink-on-load, which can be 1px off.
                    fit: "fill",
                    withoutEnlargement: true
                  });
              const quality = request.quality[format];
              const info = await operation
                .toFormat(format, formatOptions(format, quality))
                .toFile(absolutePath);

              variants.push({
                path: relativePath,
                width: info.width,
                height: info.height,
                format
              });
            }
          }

          return { width: sourceWidth, height: sourceHeight, variants };
        }

        async function imageMetadata(request) {
          const metadata = await sharpFor(request)(request.sourcePath).metadata();
          const swapsAxes = [5, 6, 7, 8].includes(metadata.orientation);
          const width = metadata.autoOrient?.width || (swapsAxes ? metadata.height : metadata.width);
          const height = metadata.autoOrient?.height || (swapsAxes ? metadata.width : metadata.height);
          return {
            width,
            height,
            format: outputFormat(metadata.format)
          };
        }

        async function imageMetadataBatch(request) {
          const metadata = {};
          for (const sourcePath of request.sourcePaths) {
            metadata[sourcePath] = await imageMetadata({
              packageJsonPath: request.packageJsonPath,
              sourcePath
            });
          }
          return {
            metadata,
            toolchain: {
              versions: sharpFor(request).versions,
              platform: process.platform,
              arch: process.arch
            }
          };
        }

        async function processImageBatch(request) {
          const results = [];
          for (const job of request.jobs) {
            results.push(await processImage({
              ...job,
              packageJsonPath: request.packageJsonPath
            }));
          }
          return results;
        }
      JAVASCRIPT

      def initialize(package_json_path:)
        @package_json_path = File.realpath(package_json_path)
        @context = RUNTIME.compile(SOURCE)
        @metadata_calls = 0
        @process_calls = 0
        @last_process_job_count = 0
      end

      def process(jobs)
        @process_calls += 1
        @last_process_job_count = jobs.length
        call("processImageBatch", jobs: jobs)
      end

      def metadata(paths)
        @metadata_calls += 1
        result = call("imageMetadataBatch", sourcePaths: paths.map { |path| File.expand_path(path) })
        @toolchain = result.fetch("toolchain")
        result.fetch("metadata")
      end

      def context_id
        @context.object_id
      end

      private

      def call(function, request)
        payload = request.merge(packageJsonPath: @package_json_path)
        @context.call(function, payload)
      rescue ExecJS::ProgramError => error
        raise Error, "Sharp #{function} failed: #{error.message}"
      end
    end
  end
end
