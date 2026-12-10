# frozen_string_literal: true

require "nokogiri"
require_relative "urls"

module Bridgetown
  module ImagePipeline
    class Inspector
      def initialize(pipeline:, config:)
        @pipeline = pipeline
        @config = config
      end

      def rewrite(document)
        return document unless @config.auto_rewrite

        self.class.find_imgs(document).each { |image| process_img(image, document) }
        document
      end

      def self.find_imgs(document)
        document.xpath(".//*[local-name()='img']")
      end

      private

      def process_img(image, document)
        return unless eligible?(image)

        preset = image["data-image-preset"] || @config.default_preset
        image.remove_attribute("data-image-preset")
        entry = @pipeline.resolve(image["src"], preset: preset)
        return unless entry

        ensure_dimensions(image, entry)
        image["loading"] ||= "lazy"
        image["decoding"] ||= "async"
        ensure_img_srcset(image, entry, preset)

        # An original-format-only preset needs no picture wrapper. Preserve
        # the existing inline/flex geometry around logos and similar images.
        return if @config.formats_for(preset).empty?

        picture = build_picture(image, entry, document, preset)
        image.replace(picture).tap { picture.add_child(image) }
      end

      def eligible?(image)
        return false if image.parent&.name == "picture"
        return false if image.has_attribute?("data-no-pipeline")
        return false if image.has_attribute?("srcset")

        true
      end

      def build_picture(image, entry, document, preset)
        picture = Nokogiri::XML::Node.new("picture", document)
        @config.formats_for(preset).each do |format|
          variants = entry[:variants].select { |variant| variant[:format] == format }
          next if variants.empty?

          source = Nokogiri::XML::Node.new("source", document)
          source["type"] = "image/#{format}"
          source["srcset"] = Urls.srcset(variants)
          source["sizes"] = image["sizes"] if image["sizes"]
          picture.add_child(source)
        end
        picture
      end

      def ensure_dimensions(image, entry)
        image["width"] ||= entry[:width].to_s
        image["height"] ||= entry[:height].to_s
      end

      def ensure_img_srcset(image, entry, preset)
        image["sizes"] ||= @config.preset(preset)[:default_sizes] || "100vw"
        fallback = entry[:variants].reject { |variant| %i[avif webp].include?(variant[:format]) }
        return if fallback.empty?

        image["srcset"] = Urls.srcset(fallback)
        smallest = fallback.min_by { |variant| variant[:width] }
        image["src"] = Urls.encode_path(smallest[:path]) if smallest
      end
    end
  end
end
