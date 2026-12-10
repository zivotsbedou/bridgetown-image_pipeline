# frozen_string_literal: true

module Bridgetown
  module ImagePipeline
    # Registered by the `bridgetown-image_pipeline` initializer. Reads its
    # settings from `image_pipeline` in bridgetown.config.yml.
    class Builder < Bridgetown::Builder
      def build
        @pipeline_config = Config.from(**pipeline_options)
        @pipeline = Pipeline.new(
          config: @pipeline_config,
          root_dir: site.root_dir,
          output_root: site.in_dest_dir,
          cache_root: File.expand_path(@pipeline_config.cache_dir, site.root_dir)
        )
        attach_to_site
        hook(:site, :pre_render) do
          if (data_key = @pipeline_config.asset_aliases_data)
            @pipeline.asset_aliases = site.data[data_key]
          end
          @pipeline.refresh
        end
        hook(:site, :post_render) { @pipeline.flush }
        if @pipeline_config.auto_rewrite
          inspector = Inspector.new(pipeline: @pipeline, config: @pipeline_config)
          inspect_html { |document| inspector.rewrite(document) }
        end
        helper :picture_tag
        helper :image_srcset
        helper :image_url
      end

      def picture_tag(...) = template_helpers.picture_tag(...)

      def image_srcset(...) = template_helpers.image_srcset(...)

      def image_url(...) = template_helpers.image_url(...)

      private

      def template_helpers
        current_site = helpers.site
        Helpers.new(pipeline: current_site.image_pipeline, config: current_site.image_pipeline_config)
      end

      def pipeline_options
        (config["image_pipeline"] || {}).to_h.transform_keys(&:to_sym)
      end

      def attach_to_site
        pipeline = @pipeline
        pipeline_config = @pipeline_config
        site.define_singleton_method(:image_pipeline) { pipeline }
        site.define_singleton_method(:image_pipeline_config) { pipeline_config }
      end
    end
  end
end
