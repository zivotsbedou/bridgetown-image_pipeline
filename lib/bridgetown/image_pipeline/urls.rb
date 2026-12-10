# frozen_string_literal: true

require "uri"

module Bridgetown
  module ImagePipeline
    module Urls
      module_function

      # Manifest paths are filesystem paths. Keep slashes and URL-safe
      # characters; encode spaces, delimiters and literal percent signs.
      def encode_path(path)
        URI::RFC2396_PARSER.escape(path, /[^a-zA-Z0-9\-._~\/]/)
      end

      def srcset(variants)
        variants.map { |variant| "#{encode_path(variant[:path])} #{variant[:width]}w" }.join(", ")
      end

      # Optional filename mapping (old public path => new public path) applied
      # to originals and their nested variants. Cache keys keep the old paths.
      def asset_path(path, aliases)
        return path if aliases.nil? || aliases.empty?

        path.gsub(/(?:#{Regexp.union(aliases.keys).source})(?=\/|\z)/) { |source| aliases.fetch(source) }
      end
    end
  end
end
