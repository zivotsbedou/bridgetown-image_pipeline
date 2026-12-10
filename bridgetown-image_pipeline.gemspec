# frozen_string_literal: true

require_relative "lib/bridgetown/image_pipeline/version"

Gem::Specification.new do |spec|
  spec.name = "bridgetown-image_pipeline"
  spec.version = Bridgetown::ImagePipeline::VERSION
  spec.authors = ["Michal Cichra"]
  spec.summary = "Build-time responsive images (Sharp on Bun) for Bridgetown sites"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3"
  spec.homepage = "https://github.com/zivotsbedou/bridgetown-image_pipeline"
  spec.files = Dir["lib/**/*.{rb,js}", "README.md", "LICENSE"]
  spec.require_paths = ["lib"]

  spec.add_dependency "bridgetown", ">= 2.0", "< 3"
  spec.add_dependency "bundlebun"
  spec.add_dependency "execjs"
  spec.add_dependency "nokogiri"
end
