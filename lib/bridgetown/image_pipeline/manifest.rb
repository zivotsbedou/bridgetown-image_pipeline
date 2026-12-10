# frozen_string_literal: true

require "fileutils"
require "json"

module Bridgetown
  module ImagePipeline
    class Manifest
      def initialize(cache_dir:)
        @cache_dir = cache_dir
        FileUtils.mkdir_p(@cache_dir)
        @entries = {}
      end

      def put(src, preset, entry, cache_key:)
        put_all([{src: src, preset: preset, entry: entry, cache_key: cache_key}]).first
      end

      def put_all(records)
        normalized = records.map do |record|
          record.merge(entry: deep_symbolize(record.fetch(:entry)))
        end
        paths = normalized.flat_map { |record| record[:entry][:variants].map { |variant| variant[:path] } }
        invalidate_conflicts(paths, except: normalized.map { |record| record.fetch(:cache_key) })
        normalized.map do |record|
          entry = record.fetch(:entry)
          @entries[[record.fetch(:src), record.fetch(:preset).to_sym]] = entry
          File.write(cache_file(record.fetch(:cache_key)), JSON.generate(entry))
          entry
        end
      end

      def fetch_cached(cache_key)
        path = cache_file(cache_key)
        return unless File.exist?(path)

        deep_symbolize(JSON.parse(File.read(path)))
      rescue JSON::ParserError
        FileUtils.rm_f(path)
        nil
      end

      def register_cached(src, preset, entry)
        @entries[[src, preset.to_sym]] = entry
      end

      def find(src, preset)
        @entries[[src, preset.to_sym]]
      end

      def clear
        @entries.clear
      end

      private

      def cache_file(cache_key)
        File.join(@cache_dir, "#{cache_key}.manifest.json")
      end

      def invalidate_conflicts(paths, except:)
        conflicting = paths.to_h { |path| [path, true] }
        retained = except.to_h { |key| [cache_file(key), true] }
        Dir.glob(File.join(@cache_dir, "*.manifest.json")).each do |path|
          next if retained[path]

          entry = deep_symbolize(JSON.parse(File.read(path)))
          FileUtils.rm_f(path) if entry[:variants].any? { |variant| conflicting[variant[:path]] }
        rescue JSON::ParserError
          FileUtils.rm_f(path)
        end
      end

      def deep_symbolize(object)
        case object
        when Hash
          object.each_with_object({}) { |(key, value), result| result[key.to_sym] = deep_symbolize(value) }
        when Array
          object.map { |value| deep_symbolize(value) }
        when String
          %w[avif webp jpeg jpg png].include?(object) ? object.to_sym : object
        else
          object
        end
      end
    end
  end
end
