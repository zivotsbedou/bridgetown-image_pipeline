# frozen_string_literal: true

require "streamlined/helpers"
require_relative "urls"

module Bridgetown
  module ImagePipeline
    class Helpers
      include ::Streamlined::Helpers

      def initialize(pipeline:, config:)
        @pipeline = pipeline
        @config = config
      end

      # `art:` adds art-directed sources ahead of the default ones, each a
      # hash with `media:` and `src:` (and optionally its own `sizes:`), e.g.
      # art: [{media: "(min-width: 768px)", src: "/images/wide.jpg"}].
      def picture_tag(src, alt: "", sizes: nil, priority: false, preset: nil, art: [], **attrs)
        entry = @pipeline.resolve(src, preset: preset)
        return fallback_img(src, alt: alt, sizes: sizes, priority: priority, attrs: attrs) unless entry

        formats = @config.formats_for(preset)
        sources = art.flat_map { |source| art_sources(source, preset: preset, sizes: sizes, formats: formats) }
        sources += picture_sources(entry, sizes: sizes, formats: formats)
        image = img_for_entry(entry, src: src, alt: alt, sizes: sizes, priority: priority, attrs: attrs)
        "<picture>#{sources.join}#{image}</picture>".html_safe
      end

      # The srcset of one format (the source's own format by default), for
      # markup the helper above can't produce, like art-directed <source media>.
      # Returns nil when the pipeline has no variants for the source.
      def image_srcset(src, preset: nil, format: nil)
        entry = @pipeline.resolve(src, preset: preset)
        return missing(src) unless entry

        variants = variants_in(entry, format)
        variants.empty? ? nil : Urls.srcset(variants)
      end

      # The URL of a single variant: the widest one not wider than `width`
      # (the narrowest one if all are wider), in `format` or the source's own
      # format. Falls back to the original URL when there is no variant.
      def image_url(src, width:, preset: nil, format: nil)
        entry = @pipeline.resolve(src, preset: preset)
        return missing(src) || src unless entry

        variants = variants_in(entry, format).sort_by { |variant| variant[:width] }
        variant = variants.reverse.find { |candidate| candidate[:width] <= width } || variants.first
        variant ? Urls.encode_path(variant[:path]) : src
      end

      private

      def variants_in(entry, format)
        if format
          format = format.to_sym == :jpg ? :jpeg : format.to_sym
          entry[:variants].select { |variant| variant[:format] == format }
        else
          # The source's own format; a WebP/AVIF source has only modern variants.
          fallback = entry[:variants].reject { |variant| %i[avif webp].include?(variant[:format]) }
          fallback.empty? ? entry[:variants] : fallback
        end
      end

      def missing(src)
        raise MissingSourceError, "image not in pipeline manifest: #{src}" if @config.fail_on_missing

        warn "[image-pipeline] no manifest entry for #{src}"
        nil
      end

      def picture_sources(entry, sizes:, formats:, media: nil)
        formats.filter_map do |format|
          variants = entry[:variants].select { |variant| variant[:format] == format }
          next if variants.empty?

          srcset = Urls.srcset(variants)
          "<source#{html_attributes(media: media, type: "image/#{format}", srcset: srcset, sizes: sizes, prefix_space: true)}>"
        end
      end

      def art_sources(source, preset:, sizes:, formats:)
        media = source.fetch(:media)
        sizes = source.fetch(:sizes, sizes)
        entry = @pipeline.resolve(source.fetch(:src), preset: preset)
        missing(source[:src]) unless entry
        if entry.nil? || entry[:variants].empty?
          return ["<source#{html_attributes(media: media, srcset: Urls.encode_path(source[:src]), prefix_space: true)}>"]
        end

        fallback = variants_in(entry, nil)
        modern = picture_sources(entry, sizes: sizes, formats: formats - fallback.map { |variant| variant[:format] }.uniq, media: media)
        modern + ["<source#{html_attributes(media: media, srcset: Urls.srcset(fallback), sizes: sizes, prefix_space: true)}>"]
      end

      def img_for_entry(entry, src:, alt:, sizes:, priority:, attrs:)
        fallback_variants = variants_in(entry, nil)
        default = fallback_variants.find { |variant| variant[:width] == middle_width(fallback_variants) } || fallback_variants.last
        srcset = Urls.srcset(fallback_variants)
        intrinsic_width, intrinsic_height = intrinsic_dimensions(entry, default, attrs)
        merged = {
          src: default ? Urls.encode_path(default[:path]) : src,
          srcset: srcset.empty? ? nil : srcset,
          sizes: sizes,
          width: intrinsic_width,
          height: intrinsic_height,
          alt: alt,
          loading: priority ? "eager" : "lazy",
          decoding: "async",
          fetchpriority: priority ? "high" : nil
        }.merge(attrs)
        "<img#{html_attributes(merged, prefix_space: true)}>"
      end

      def fallback_img(src, alt:, sizes:, priority:, attrs:)
        raise MissingSourceError, "image not in pipeline manifest: #{src}" if @config.fail_on_missing

        warn "[image-pipeline] no manifest entry for #{src}; rendering plain <img>"
        merged = {
          src: src,
          alt: alt,
          sizes: sizes,
          loading: priority ? "eager" : "lazy",
          decoding: "async",
          fetchpriority: priority ? "high" : nil
        }.merge(attrs)
        "<img#{html_attributes(merged, prefix_space: true)}>"
      end

      def middle_width(variants)
        widths = variants.map { |variant| variant[:width] }.sort
        widths[widths.length / 2]
      end

      def intrinsic_dimensions(entry, default, attrs)
        width = attrs.fetch(:width) { default ? default[:width] : entry[:width] }
        image = default || entry
        height = attrs.fetch(:height) { (image[:height] * width.to_f / image[:width]).round }
        [width, height]
      end
    end
  end
end
