# frozen_string_literal: true

require_relative "bridgetown/image_pipeline"

# In config/initializers.rb: init :"bridgetown-image_pipeline"
Bridgetown.initializer :"bridgetown-image_pipeline" do |config|
  require_relative "bridgetown/image_pipeline/builder"
  config.builder Bridgetown::ImagePipeline::Builder
end
