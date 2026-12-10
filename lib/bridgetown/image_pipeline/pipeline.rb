# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "uri"
require_relative "urls"

module Bridgetown
  module ImagePipeline
    class Pipeline
      CACHE_VERSION = "sharp-4-digests".freeze

      attr_reader :processor
      attr_reader :asset_aliases

      def initialize(config:, root_dir:, output_root:, cache_root:, package_json_path: nil, asset_aliases: {})
        @config = config
        @root_dir = File.realpath(root_dir)
        @output_root = output_root
        @manifest = Manifest.new(cache_dir: cache_root)
        @derivative_root = File.join(cache_root, "files")
        @package_json_path = package_json_path || File.join(@root_dir, "package.json")
        @processor = Processor.new(
          config: config,
          derivative_root: @derivative_root,
          package_json_path: @package_json_path
        )
        @sources = {}
        self.asset_aliases = asset_aliases
        @canonical_sources = {}
        @metadata = {}
        @pending = {}
        @materialized = {}
      end

      def asset_aliases=(aliases)
        @asset_aliases = (aliases || {}).to_h.transform_keys(&:to_s).transform_values(&:to_s)
      end

      def refresh
        patterns = @config.source_globs.map { |glob| File.join(@root_dir, glob) }
        excludes = @config.exclude.map { |glob| File.join(@root_dir, glob) }
        paths = patterns.flat_map { |pattern| Dir.glob(pattern) }
        paths.reject! do |path|
          excludes.any? { |glob| File.fnmatch?(glob, path, File::FNM_PATHNAME | File::FNM_EXTGLOB) }
        end
        @sources = paths.uniq.sort.filter_map { |path| canonical_source(path) }.to_h
        @canonical_sources = asset_aliases.invert
        metadata_by_path = @processor.metadata_batch(@sources.values)
        @metadata = @sources.to_h do |src, path|
          [src, metadata_by_path[path]]
        end
        @manifest.clear
        @pending.clear
        @materialized.clear
        self
      end

      def resolve(src, preset: nil)
        normalized_src = normalize_src(src)
        return unless normalized_src
        normalized_src = @canonical_sources.fetch(normalized_src, normalized_src)

        source_path = @sources[normalized_src]
        return unless source_path

        preset_name = (preset || @config.default_preset).to_sym
        preset_config = @config.preset(preset_name)
        pending_key = [normalized_src, preset_name]
        return canonical_entry(@pending[pending_key][:entry]) if @pending.key?(pending_key)

        existing = @manifest.find(normalized_src, preset_name)
        return materialize(existing) if existing && derivatives_cached?(existing)

        key = cache_key(source_path, normalized_src, preset_name, preset_config)
        cached = @manifest.fetch_cached(key)
        if cached && derivatives_cached?(cached)
          @manifest.register_cached(normalized_src, preset_name, cached)
          return materialize(cached)
        end

        metadata = @metadata[normalized_src]
        return if metadata.nil? || metadata[:error]

        entry = predicted_entry(
          normalized_src,
          metadata,
          preset_name,
          preset_config,
          digest: @config.digest ? key : nil
        )
        @manifest.register_cached(normalized_src, preset_name, entry)
        @pending[pending_key] = {
          src: normalized_src,
          preset_name: preset_name,
          cache_key: key,
          entry: entry,
          job: {
            source_path: source_path,
            source_id: normalized_src.delete_prefix("/"),
            digest: @config.digest ? key : nil,
            preset_name: preset_name,
            preset: preset_config,
            metadata: metadata
          }
        }
        canonical_entry(entry)
      end

      def flush
        materialize_history if @config.digest
        return if @pending.empty?

        pending = @pending.values
        results = @processor.process_batch(pending.map { |item| item[:job] })
        unless results.length == pending.length
          raise Error, "Sharp returned #{results.length} image results for #{pending.length} jobs"
        end

        pending.zip(results).each do |item, result|
          verify_prediction!(item[:entry], result)
        end
        @manifest.put_all(pending.zip(results).map do |item, result|
          {
            src: item[:src],
            preset: item[:preset_name],
            entry: result,
            cache_key: item[:cache_key]
          }
        end)
        results.each { |result| materialize(result) }
        @pending.clear
      end

      private

      def predicted_entry(src, metadata, preset_name, preset, digest: nil)
        formats = @config.formats_for(preset_name)
        formats += [metadata[:format]] unless preset[:original_format] == false
        formats = formats.uniq
        variants = requested_dimensions(preset).flat_map do |width, height|
          next [] if width > metadata[:width] || (height && height > metadata[:height])

          output_height = height || (metadata[:height] * width.to_f / metadata[:width]).round(half: :even)
          formats.map do |format|
            label = height ? "#{width}x#{height}" : "#{width}w"
            extension = format == :jpeg ? "jpg" : format.to_s
            {
              path: File.join("/", @config.output_dir, *(["digests", digest] if digest),
                src.delete_prefix("/"), preset_name.to_s, "#{label}.#{extension}"),
              width: width,
              height: output_height,
              format: format == :jpg ? :jpeg : format
            }
          end
        end
        {width: metadata[:width], height: metadata[:height], variants: variants}
      end

      def requested_dimensions(preset)
        return preset[:widths].map { |width| [width, nil] } if preset[:fit] == :limit

        preset[:sizes]
      end

      def verify_prediction!(predicted, actual)
        predicted_signature = entry_signature(predicted)
        actual_signature = entry_signature(actual)
        return if predicted_signature == actual_signature

        raise Error, "Sharp output did not match the predicted image manifest: " \
          "predicted=#{predicted_signature.inspect} actual=#{actual_signature.inspect}"
      end

      def entry_signature(entry)
        [entry[:width], entry[:height], entry[:variants].map do |variant|
          [variant[:path], variant[:width], variant[:height], variant[:format]]
        end]
      end

      def normalize_src(src)
        value = src.to_s.split(/[?#]/, 2).first
        return if value.empty? || value.start_with?("//") || value.match?(/\A[a-z][a-z0-9+.-]*:/i)

        value = URI::RFC2396_PARSER.unescape(value).force_encoding("UTF-8").unicode_normalize(:nfc)
        return unless value.start_with?("/")
        return if value.split("/").include?("..")

        value
      rescue URI::InvalidURIError
        nil
      end

      def canonical_source(path)
        return unless File.file?(path)

        canonical = File.realpath(path)
        return unless canonical == @root_dir || canonical.start_with?("#{@root_dir}/")

        [public_src(path), canonical]
      rescue Errno::ENOENT, Errno::EACCES
        nil
      end

      def public_src(absolute_path)
        relative = absolute_path.delete_prefix("#{@root_dir}/")
        "/#{relative.sub(%r{\Asrc/}, "")}".unicode_normalize(:nfc)
      end

      def cache_key(source_path, normalized_src, preset_name, preset)
        digest = Digest::SHA256.new
        digest.update(File.binread(source_path))
        digest.update(CACHE_VERSION)
        digest.update(Digest::SHA256.hexdigest(SharpRuntime::SOURCE))
        digest.update(JSON.generate(
          toolchain: @processor.runtime.toolchain,
          source: normalized_src,
          preset: preset_name,
          config: preset,
          formats: @config.formats,
          output_dir: @config.output_dir,
          digest: @config.digest,
          quality: @config.quality
        ))
        digest.hexdigest
      end

      def derivatives_cached?(entry)
        entry[:variants].all? do |variant|
          File.exist?(File.join(@derivative_root, variant[:path].delete_prefix("/")))
        end
      end

      def materialize(entry)
        entry[:variants].each do |variant|
          relative_path = variant[:path].delete_prefix("/")
          next if @materialized[relative_path]

          cached_path = File.join(@derivative_root, relative_path)
          output_path = File.join(@output_root, relative_path)
          FileUtils.mkdir_p(File.dirname(output_path))
          FileUtils.cp(cached_path, output_path)
          materialize_canonical_alias(cached_path, relative_path)
          # Mutable compatibility URLs remain available, with revalidation.
          if @config.digest
            legacy_path = relative_path.sub(%r{\A(#{Regexp.escape(@config.output_dir)}/)digests/[0-9a-f]{64}/}, '\\1')
            unless legacy_path == relative_path
              legacy_output = File.join(@output_root, legacy_path)
              FileUtils.mkdir_p(File.dirname(legacy_output))
              FileUtils.cp(cached_path, legacy_output)
              materialize_canonical_alias(cached_path, legacy_path)
            end
          end
          @materialized[relative_path] = true
        end
        canonical_entry(entry)
      end

      # A restored build cache also carries assets referenced by older HTML.
      # Copy only the immutable namespace; legacy aliases always represent the
      # current build. Do not remove history or invalidate its old manifests.
      def materialize_history
        root = File.join(@derivative_root, @config.output_dir, "digests")
        Dir.glob(File.join(root, "**", "*")).each do |cached_path|
          next unless File.file?(cached_path)

          relative_path = cached_path.delete_prefix("#{@derivative_root}/")
          next if @materialized[relative_path]

          output_path = File.join(@output_root, relative_path)
          FileUtils.mkdir_p(File.dirname(output_path))
          FileUtils.cp(cached_path, output_path)
          materialize_canonical_alias(cached_path, relative_path)
          # Historical copies have no current alias yet. A later resolve or
          # a regenerated partial cache must still run materialize in full.
        end
      end

      def materialize_canonical_alias(cached_path, relative_path)
        canonical_path = Urls.asset_path(relative_path, asset_aliases)
        return if canonical_path == relative_path

        output_path = File.join(@output_root, canonical_path)
        FileUtils.mkdir_p(File.dirname(output_path))
        FileUtils.cp(cached_path, output_path)
      end

      def canonical_entry(entry)
        entry.merge(variants: entry[:variants].map do |variant|
          variant.merge(path: Urls.asset_path(variant[:path], asset_aliases))
        end)
      end
    end
  end
end
