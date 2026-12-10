# frozen_string_literal: true

module Bridgetown
  module ImagePipeline
    Config = Struct.new(
      :source_globs, :exclude, :widths, :formats, :output_dir,
      :quality, :auto_rewrite, :fail_on_missing, :digest,
      :presets, :default_preset, :cache_dir, :asset_aliases_data,
      keyword_init: true
    ) do
      DEFAULTS = {
        source_globs: ["src/images/**/*.{jpg,jpeg,png}"],
        exclude: [],
        widths: [400, 600, 800, 1200, 1600],
        formats: %i[avif webp],
        output_dir: "_bridgetown/image_pipeline",
        quality: {avif: 65, webp: 88, jpeg: 88},
        auto_rewrite: false,
        fail_on_missing: false,
        digest: false,
        presets: nil,
        default_preset: :default,
        cache_dir: ".image-pipeline-cache",
        asset_aliases_data: nil
      }.freeze

      def self.from(**overrides)
        merged = DEFAULTS.merge(overrides)
        merged[:formats] = Array(merged[:formats]).map(&:to_sym)
        merged[:quality] = DEFAULTS[:quality].merge((merged[:quality] || {}).to_h.transform_keys(&:to_sym))
        merged[:default_preset] = merged[:default_preset].to_sym
        merged[:presets] = normalize_presets(merged[:presets] || {
          merged[:default_preset] => {widths: merged[:widths], fit: :limit}
        })
        unless merged[:presets].key?(merged[:default_preset])
          raise ArgumentError, "unknown default image preset: #{merged[:default_preset]}"
        end

        new(**merged)
      end

      def preset(name = default_preset)
        presets.fetch((name || default_preset).to_sym) do
          raise ArgumentError, "unknown image preset: #{name}"
        end
      end

      def formats_for(name = default_preset)
        preset(name).fetch(:formats, formats)
      end

      def self.normalize_presets(presets)
        presets.to_h.each_with_object({}) do |(name, value), normalized|
          normalized[name.to_sym] = normalize_preset(value).freeze
        end.freeze
      end

      def self.normalize_preset(value)
        preset = value.to_h.transform_keys(&:to_sym)
        preset[:formats] = Array(preset[:formats]).map(&:to_sym) if preset.key?(:formats)
        widths = Array(preset[:widths]).map { |width| positive_integer(width, "width") }
        sizes = normalize_sizes(preset[:sizes])
        raise ArgumentError, "image preset must define exactly one of widths or sizes" if widths.empty? == sizes.empty?

        fit = (preset[:fit] || (sizes.empty? ? :limit : :fill)).to_sym
        raise ArgumentError, "unsupported image preset fit: #{fit}" unless %i[limit fill].include?(fit)

        position = (preset[:position] || :centre).to_sym
        raise ArgumentError, "unsupported image preset position: #{position}" unless position == :centre

        preset.merge(widths: widths.uniq.sort, sizes: sizes.uniq.sort, fit: fit, position: position)
      end

      def self.normalize_sizes(values)
        Array(values).map do |size|
          unless size.is_a?(Array) && size.length == 2
            raise ArgumentError, "image preset size must be [width, height]"
          end

          size.map { |dimension| positive_integer(dimension, "size") }
        end
      end

      def self.positive_integer(value, label)
        integer = Integer(value)
        raise ArgumentError, "image preset #{label} must be positive" unless integer.positive?

        integer
      rescue TypeError, ArgumentError
        raise ArgumentError, "image preset #{label} must be a positive integer"
      end
      private_class_method :normalize_presets, :normalize_preset, :normalize_sizes, :positive_integer
    end
  end
end
