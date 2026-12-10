# frozen_string_literal: true

ENV["BRIDGETOWN_ENV"] ||= "test"

require "minitest/autorun"
require "fileutils"
require "tmpdir"
require "bundlebun"
require "execjs"
require "bridgetown"

EXECJS_RUNTIME_BEFORE_IMAGE_PIPELINE = ExecJS.runtime

require_relative "../lib/bridgetown/image_pipeline"

class ImagePipelineTest < Minitest::Test
  SOURCE = File.expand_path("fixtures/src/img/sample.png", __dir__)

  def setup
    @root = Dir.mktmpdir("image-pipeline-test")
    @runtime = Bridgetown::ImagePipeline::SharpRuntime.new(
      package_json_path: File.expand_path("../package.json", __dir__)
    )
  end

  def teardown
    FileUtils.remove_entry(@root) if File.exist?(@root)
  end

  def test_loading_pipeline_does_not_replace_the_global_execjs_runtime
    assert_same EXECJS_RUNTIME_BEFORE_IMAGE_PIPELINE, ExecJS.runtime
  end

  def test_picture_helper_uses_bridgetown_html_helpers_to_escape_markup
    entry = {
      width: 96,
      height: 96,
      variants: [
        {path: "/image.webp", width: 96, height: 96, format: :webp},
        {path: "/image.png", width: 96, height: 96, format: :png}
      ]
    }
    pipeline = Object.new
    pipeline.define_singleton_method(:resolve) { |*, **| entry }
    config = Bridgetown::ImagePipeline::Config.from(formats: [:webp])

    html = Bridgetown::ImagePipeline::Helpers.new(pipeline: pipeline, config: config)
      .picture_tag("/source.png", alt: %q["<&], class: "avatar")

    assert_predicate html, :html_safe?
    assert_includes html, "<picture>"
    assert_includes html, '<source type="image/webp" srcset="/image.webp 96w">'
    assert_includes html, 'alt="&quot;&lt;&amp;"'
  end

  def test_real_sharp_metadata_and_fill_output_reuse_one_context
    context_id = @runtime.context_id
    metadata = metadata_for(SOURCE)
    result = process(preset: {fit: :fill, widths: [], sizes: [[96, 96]], position: :centre})
    output = output_path(result.fetch("variants").find { |variant| variant.fetch("format") == "webp" })
    resized = metadata_for(output)

    assert_equal({"width" => 834, "height" => 834, "format" => "png"}, metadata)
    assert_equal({"width" => 96, "height" => 96, "format" => "webp"}, resized)
    assert_path_exists output
    assert_equal context_id, @runtime.context_id
  end

  def test_picture_helper_encodes_generated_image_urls
    assert_generated_image_urls do |instance, config, src|
      html = Bridgetown::ImagePipeline::Helpers.new(pipeline: instance, config: config)
        .picture_tag(src, sizes: "96px")
      Nokogiri::HTML5.parse(html)
    end
  end

  def test_inspector_encodes_generated_image_urls
    assert_generated_image_urls do |instance, config, src|
      document = Nokogiri::HTML5.parse(%(<img src="#{src}" alt="Setkání v Brně">))
      Bridgetown::ImagePipeline::Inspector.new(pipeline: instance, config: config).rewrite(document)
      assert_equal "Setkání v Brně", document.at_css("img")["alt"]
      document
    end
  end

  def test_original_format_preset_generates_lossless_variants_and_survives_a_warm_cache
    config = Bridgetown::ImagePipeline::Config.from(
      formats: [:webp], auto_rewrite: true,
      default_preset: :logo,
      presets: {logo: {widths: [125, 250], fit: :limit, formats: [], default_sizes: "106px"}}
    )
    cache = File.join(@root, "logo-cache")
    options = {presets: config.presets, default_preset: :logo}
    cold = pipeline(output: File.join(@root, "logo-cold"), cache: cache, **options).refresh
    entry = cold.resolve("/img/sample.png", preset: :logo)
    cold.flush

    assert_equal [[125, :png], [250, :png]], entry.fetch(:variants).map { |v| [v[:width], v[:format]] }
    entry.fetch(:variants).each do |variant|
      assert_equal "png", metadata_for(File.join(@root, "logo-cold", variant[:path])).fetch("format")
    end
    helper_html = Bridgetown::ImagePipeline::Helpers.new(pipeline: cold, config: config)
      .picture_tag("/img/sample.png", preset: :logo, sizes: "106px", width: 834, height: 834)
    refute_includes helper_html, "image/webp"
    assert_includes helper_html, "125w"
    assert_includes helper_html, "250w"

    document = Nokogiri::HTML5.parse('<img src="/img/sample.png" width="834" height="834" data-image-preset="logo">')
    Bridgetown::ImagePipeline::Inspector.new(pipeline: cold, config: config).rewrite(document)
    assert_empty document.css("source")
    assert_empty document.css("picture")
    assert_equal "106px", document.at_css("img")["sizes"]
    assert_equal "834", document.at_css("img")["width"]

    warm = pipeline(output: File.join(@root, "logo-warm"), cache: cache, **options).refresh
    assert_equal entry, warm.resolve("/img/sample.png", preset: :logo)
    warm.flush
    assert_equal 0, warm.processor.runtime.process_calls
    entry.fetch(:variants).each do |variant|
      assert_path_exists File.join(@root, "logo-warm", variant[:path])
    end
  end

  def test_real_sharp_limit_output_preserves_ratio_and_does_not_upscale
    result = process(preset: {fit: :limit, widths: [120, 1200], sizes: [], position: :centre})
    webp = result.fetch("variants").select { |variant| variant.fetch("format") == "webp" }

    assert_equal [[120, 120]], webp.map { |variant| [variant.fetch("width"), variant.fetch("height")] }
    assert_equal({"width" => 120, "height" => 120, "format" => "webp"}, metadata_for(output_path(webp.first)))
  end

  def test_missing_and_malformed_images_raise_pipeline_errors
    error = assert_raises(Bridgetown::ImagePipeline::Error) { metadata_for(File.join(@root, "missing.png")) }
    assert_match(/missing\.png/, error.message)

    malformed = File.join(@root, "malformed.png")
    File.write(malformed, "not an image")
    error = assert_raises(Bridgetown::ImagePipeline::Error) { metadata_for(malformed) }
    assert_match(/Sharp imageMetadataBatch failed/, error.message)
  end

  def test_pipeline_batches_cold_generation_and_skips_warm_generation
    cache = File.join(@root, "cache")
    cold_output = File.join(@root, "cold-output")
    cold = pipeline(output: cold_output, cache: cache).refresh

    assert_equal 1, cold.processor.runtime.metadata_calls
    assert_equal 0, cold.processor.runtime.process_calls
    first = cold.resolve("/img/sample.png", preset: :square)
    assert_equal first, cold.resolve("/img/sample.png", preset: :square), "duplicate resolves must share one pending job"
    cold_webp = first.fetch(:variants).find { |variant| variant.fetch(:format) == :webp }
    cold_path = File.join(cold_output, cold_webp.fetch(:path).delete_prefix("/"))
    refute_path_exists cold_path, "derivatives must wait for the post-render flush"

    cold.flush

    assert_equal 1, cold.processor.runtime.process_calls
    assert_equal 1, cold.processor.runtime.last_process_job_count
    assert_path_exists cold_path

    warm_output = File.join(@root, "warm-output")
    warm = pipeline(output: warm_output, cache: cache).refresh
    warm_entry = warm.resolve("/img/sample.png", preset: :square)
    warm.flush
    warm_webp = warm_entry.fetch(:variants).find { |variant| variant.fetch(:format) == :webp }
    warm_path = File.join(warm_output, warm_webp.fetch(:path).delete_prefix("/"))

    assert_equal 1, warm.processor.runtime.metadata_calls
    assert_equal 0, warm.processor.runtime.process_calls
    assert_path_exists warm_path, "warm cache must rematerialize output without generation"
  end

  def test_cache_identity_keeps_byte_identical_sources_separate_after_mutation_and_rollback
    site_root = File.join(@root, "cache-identity-site")
    image_root = File.join(site_root, "src", "img")
    cache = File.join(@root, "cache-identity-cache")
    output = File.join(@root, "cache-identity-output")
    source_a = File.join(image_root, "a.png")
    source_b = File.join(image_root, "b.png")
    different_image = File.expand_path("fixtures/src/img/sample.jpeg", __dir__)
    FileUtils.mkdir_p(image_root)
    FileUtils.cp(SOURCE, source_a)
    FileUtils.cp(SOURCE, source_b)

    cold = pipeline(output: output, cache: cache, root: site_root,
      source_globs: ["src/img/*.{png,jpg,jpeg}"]).refresh
    original_a = cold.resolve("/img/a.png", preset: :square)
    original_b = cold.resolve("/img/b.png", preset: :square)
    cold.flush

    assert_equal 1, cold.processor.runtime.process_calls
    assert_equal 2, cold.processor.runtime.last_process_job_count
    refute_equal original_a.dig(:variants, 0, :path), original_b.dig(:variants, 0, :path)
    expected_a_digest = derivative_digest(output, original_a)
    expected_b_digest = derivative_digest(output, original_b)
    assert_equal expected_a_digest, expected_b_digest

    FileUtils.cp(different_image, source_a)
    mutated = pipeline(output: output, cache: cache, root: site_root,
      source_globs: ["src/img/*.{png,jpg,jpeg}"]).refresh
    mutated_a = mutated.resolve("/img/a.png", preset: :square)
    mutated.flush

    assert_equal 1, mutated.processor.runtime.process_calls
    assert_equal 1, mutated.processor.runtime.last_process_job_count
    refute_equal expected_a_digest, derivative_digest(output, mutated_a)

    FileUtils.cp(SOURCE, source_a)
    rolled_back = pipeline(output: output, cache: cache, root: site_root,
      source_globs: ["src/img/*.{png,jpg,jpeg}"]).refresh
    restored_b = rolled_back.resolve("/img/b.png", preset: :square)
    restored_a = rolled_back.resolve("/img/a.png", preset: :square)
    rolled_back.flush

    assert_equal 1, rolled_back.processor.runtime.process_calls
    assert_equal 1, rolled_back.processor.runtime.last_process_job_count
    assert_equal original_b, restored_b
    assert_equal original_a, restored_a
    assert_equal expected_b_digest, derivative_digest(output, restored_b)
    assert_equal expected_a_digest, derivative_digest(output, restored_a)
  end

  def test_source_resolution_is_unicode_safe_and_output_paths_are_collision_safe
    site_root = File.join(@root, "site")
    image_root = File.join(site_root, "src", "img")
    FileUtils.mkdir_p(image_root)
    decomposed_name = "c\u030Cla\u0301nek.png"
    FileUtils.cp(SOURCE, File.join(image_root, decomposed_name))
    FileUtils.cp(SOURCE, File.join(image_root, "same.png"))
    FileUtils.cp(File.expand_path("fixtures/src/img/sample.jpeg", __dir__), File.join(image_root, "same.jpg"))
    File.symlink(SOURCE, File.join(image_root, "escaped.png"))

    pipeline = pipeline(
      output: File.join(@root, "unicode-output"),
      cache: File.join(@root, "unicode-cache"),
      root: site_root,
      source_globs: ["src/img/**/*.{jpg,jpeg,png,webp}"]
    ).refresh
    unicode = pipeline.resolve("/img/článek.png", preset: :square)
    png = pipeline.resolve("/img/same.png", preset: :square)
    jpg = pipeline.resolve("/img/same.jpg", preset: :square)
    wide = pipeline.resolve("/img/same.png", preset: :wide)

    refute_nil unicode
    refute_nil png
    refute_nil jpg
    refute_nil wide
    assert_nil pipeline.resolve("/img/escaped.png", preset: :square)
    assert_nil pipeline.resolve("/img/../outside.png", preset: :square)
    assert_nil pipeline.resolve("https://example.com/image.png", preset: :square)
    refute_equal png.dig(:variants, 0, :path), jpg.dig(:variants, 0, :path)
    assert_includes png.dig(:variants, 0, :path), "/same.png/"
    assert_includes jpg.dig(:variants, 0, :path), "/same.jpg/"

    pipeline.flush

    assert_equal 1, pipeline.processor.runtime.process_calls
    assert_equal 4, pipeline.processor.runtime.last_process_job_count,
      "multiple sources and presets must share one generation call"
  end

  def test_digests_preserve_bytes_and_retain_old_urls_across_builds
    cache = File.join(@root, "digest-cache")
    plain_output = File.join(@root, "plain-output")
    plain = pipeline(output: plain_output, cache: cache).refresh
    plain_entry = plain.resolve("/img/sample.png", preset: :square)
    plain.flush

    cold_output = File.join(@root, "digest-output")
    cold = pipeline(output: cold_output, cache: cache, digest: true).refresh
    entry = cold.resolve("/img/sample.png", preset: :square)
    cold.flush
    assert_match %r{\A/images/digests/[0-9a-f]{64}/img/sample\.png/square/96x96\.webp\z}, entry.dig(:variants, 0, :path)
    assert_equal derivative_digest(plain_output, plain_entry), derivative_digest(cold_output, entry)
    assert_equal derivative_digest(plain_output, plain_entry), derivative_digest(cold_output, plain_entry),
      "the old mutable URL must remain available with identical bytes"
    assert cold.processor.runtime.toolchain.fetch("versions").key?("vips")

    warm_output = File.join(@root, "digest-warm-output")
    warm = pipeline(output: warm_output, cache: cache, digest: true).refresh
    assert_equal entry, warm.resolve("/img/sample.png", preset: :square)
    warm.flush
    assert_equal 0, warm.processor.runtime.process_calls

    changed_output = File.join(@root, "digest-changed-output")
    changed = pipeline(output: changed_output, cache: cache, digest: true,
      quality: {webp: 70, png: 85}).refresh
    changed_entry = changed.resolve("/img/sample.png", preset: :square)
    changed.flush
    refute_equal entry.dig(:variants, 0, :path), changed_entry.dig(:variants, 0, :path)
    refute_equal derivative_digest(cold_output, entry), derivative_digest(changed_output, changed_entry)
    assert_equal derivative_digest(cold_output, entry), derivative_digest(changed_output, entry),
      "a fresh output directory must still serve the previous immutable URL"
    assert_equal derivative_digest(changed_output, changed_entry), derivative_digest(changed_output, plain_entry),
      "the mutable alias must follow the current build"

    rollback_output = File.join(@root, "digest-rollback-output")
    rollback = pipeline(output: rollback_output, cache: cache, digest: true).refresh
    assert_equal entry, rollback.resolve("/img/sample.png", preset: :square)
    rollback.flush
    assert_equal 0, rollback.processor.runtime.process_calls, "immutable derivatives survive a rollback"
    assert_equal derivative_digest(changed_output, changed_entry), derivative_digest(rollback_output, changed_entry)

    late_output = File.join(@root, "digest-late-output")
    late = pipeline(output: late_output, cache: cache, digest: true).refresh
    late.flush
    assert_equal entry, late.resolve("/img/sample.png", preset: :square)
    assert_equal derivative_digest(cold_output, entry), derivative_digest(late_output, plain_entry),
      "historical materialization must not suppress a later current compatibility alias"
  end

  def test_digest_changes_when_source_changes_and_returns_on_incremental_rollback
    root = File.join(@root, "digest-source")
    FileUtils.mkdir_p(File.join(root, "src/img"))
    source = File.join(root, "src/img/sample.png")
    FileUtils.cp(SOURCE, source)
    cache = File.join(@root, "digest-source-cache")
    output = File.join(@root, "digest-source-output")
    instance = pipeline(output: output, cache: cache, root: root, digest: true).refresh
    original = instance.resolve("/img/sample.png", preset: :square)
    wide = instance.resolve("/img/sample.png", preset: :wide)
    instance.flush
    refute_equal original.dig(:variants, 0, :path), wide.dig(:variants, 0, :path)
    bytes = derivative_digest(output, original)

    FileUtils.cp(File.expand_path("fixtures/src/img/sample.jpeg", __dir__), source)
    instance.refresh
    changed = instance.resolve("/img/sample.png", preset: :square)
    instance.flush
    refute_equal original.dig(:variants, 0, :path), changed.dig(:variants, 0, :path)
    assert_equal bytes, derivative_digest(output, original)

    FileUtils.cp(SOURCE, source)
    instance.refresh
    assert_equal original, instance.resolve("/img/sample.png", preset: :square)
    instance.flush
    assert_equal 2, instance.processor.runtime.process_calls, "rollback must use the retained cache"
  end

  def test_source_filename_aliases_reuse_cache_and_preserve_historical_image_urls
    root = File.join(@root, "filename-alias")
    FileUtils.mkdir_p(File.join(root, "src/img"))
    FileUtils.cp(SOURCE, File.join(root, "src/img/příručka 1.2.png"))
    cache = File.join(@root, "filename-alias-cache")
    options = {root: root, cache: cache, source_globs: ["src/img/*.png"], digest: true}
    before = pipeline(output: File.join(@root, "before-alias"), **options).refresh
    original = before.resolve("/img/příručka 1.2.png", preset: :square)
    before.flush

    output = File.join(@root, "after-alias")
    aliases = {"/img/příručka 1.2.png" => "/img/prirucka-1-2.png"}
    after = pipeline(output: output, asset_aliases: aliases, **options).refresh
    canonical = after.resolve("/img/prirucka-1-2.png", preset: :square)
    after.flush
    assert_equal 0, after.processor.runtime.process_calls, "An alias must not invalidate the existing image cache"
    assert_equal original.dig(:variants, 0, :path).sub("příručka 1.2", "prirucka-1-2"), canonical.dig(:variants, 0, :path)
    assert_equal derivative_digest(output, original), derivative_digest(output, canonical)

    history_output = File.join(@root, "alias-history")
    history = pipeline(output: history_output, asset_aliases: aliases, **options).refresh
    history.flush
    assert_equal derivative_digest(output, original), derivative_digest(history_output, original)
    assert_equal derivative_digest(output, canonical), derivative_digest(history_output, canonical)
  end

  def test_image_url_and_srcset_pick_variants_by_format_and_width
    helpers = Bridgetown::ImagePipeline::Helpers.new(pipeline: stub_pipeline(sample_entry), config: Bridgetown::ImagePipeline::Config.from(formats: [:webp]))

    assert_equal "/a/200w.png", helpers.image_url("/src.png", width: 250)
    assert_equal "/a/400w.webp", helpers.image_url("/src.png", width: 400, format: :webp)
    assert_equal "/a/200w.webp", helpers.image_url("/src.png", width: 100, format: :webp)
    assert_equal "/a/200w.png 200w, /a/400w.png 400w", helpers.image_srcset("/src.png")
    assert_equal "/a/200w.webp 200w, /a/400w.webp 400w", helpers.image_srcset("/src.png", format: :webp)
  end

  def test_image_url_falls_back_to_the_original_without_variants
    helpers = Bridgetown::ImagePipeline::Helpers.new(pipeline: stub_pipeline({width: 10, height: 10, variants: []}), config: Bridgetown::ImagePipeline::Config.from(formats: [:webp]))

    assert_equal "/small.png", helpers.image_url("/small.png", width: 400)
  end

  def test_picture_tag_renders_art_directed_sources_first
    helpers = Bridgetown::ImagePipeline::Helpers.new(pipeline: stub_pipeline(sample_entry), config: Bridgetown::ImagePipeline::Config.from(formats: [:webp]))
    html = helpers.picture_tag("/src.png", sizes: "200px", width: 200, height: nil, loading: nil,
      art: [{media: "(min-width: 768px)", src: "/wide.png"}])
    document = Nokogiri::HTML5.fragment(html)
    sources = document.css("source")

    assert_equal ["(min-width: 768px)", "(min-width: 768px)", nil], sources.map { |source| source["media"] }
    assert_equal ["image/webp", nil, "image/webp"], sources.map { |source| source["type"] }
    image = document.at_css("img")
    assert_equal "200", image["width"]
    refute image.has_attribute?("height")
    refute image.has_attribute?("loading")
  end

  def test_presets_can_skip_the_source_format
    output = File.join(@root, "modern-only")
    instance = pipeline(output: output, cache: File.join(@root, "modern-cache"),
      presets: {square: {sizes: [[96, 96]], fit: :fill, original_format: false}}).refresh
    entry = instance.resolve("/img/sample.png")
    instance.flush

    assert_equal [:webp], entry.fetch(:variants).map { |variant| variant[:format] }
    assert_path_exists File.join(output, entry.fetch(:variants).first[:path])
  end

  def test_limit_heights_match_the_prediction_for_awkward_ratios
    output = File.join(@root, "ratio")
    instance = pipeline(output: output, cache: File.join(@root, "ratio-cache"),
      source_globs: ["src/img/sample.jpeg"], default_preset: :wide,
      presets: {wide: {widths: [333, 201, 97], fit: :limit}}).refresh
    entry = instance.resolve("/img/sample.jpeg")
    instance.flush

    assert_equal [[97, 73], [201, 151], [333, 250]], entry.fetch(:variants).select { |variant| variant[:format] == :jpeg }.map { |variant| [variant[:width], variant[:height]] }
  end

  private

  def assert_generated_image_urls
    site_root = File.join(@root, "url-site")
    image_root = File.join(site_root, "src/img")
    FileUtils.mkdir_p(image_root)
    FileUtils.cp(SOURCE, File.join(image_root, "Snímek 100% #1,2?.png"))
    src = "/img/Sn%C3%ADmek%20100%25%20%231%2C2%3F.png"
    output = File.join(@root, "url-output")
    instance = pipeline(output: output, cache: File.join(@root, "url-cache"),
      root: site_root, source_globs: ["src/img/*.png"],
      asset_aliases: {"/img/Snímek 100% #1,2?.png" => "/img/Snimek-100%-#1,2?.png"}).refresh
    assert_equal instance.resolve(src, preset: :square),
      instance.resolve("/img/Snimek-100%25-%231%2C2%3F.png", preset: :square)
    config = Bridgetown::ImagePipeline::Config.from(formats: [:webp], auto_rewrite: true,
      default_preset: :square, presets: {square: {sizes: [[96, 96]], fit: :fill}})
    document = yield instance, config, src
    instance.flush

    prefix = "/images/img/Snimek-100%25-%231%2C2%3F.png/square/96x96"
    assert_equal "#{prefix}.webp 96w", document.at_css("source")["srcset"]
    assert_equal "#{prefix}.png 96w", document.at_css("img")["srcset"]
    assert_equal "#{prefix}.png", document.at_css("img")["src"]
    document.css("[srcset]").each do |node|
      url, descriptor = node["srcset"].split
      assert_equal "96w", descriptor
      assert_path_exists File.join(output, URI::RFC2396_PARSER.unescape(url).delete_prefix("/"))
      legacy = URI::RFC2396_PARSER.unescape(url).sub("Snimek-100%-#1,2?", "Snímek 100% #1,2?")
      assert_path_exists File.join(output, legacy.delete_prefix("/"))
      assert_equal File.binread(File.join(output, legacy.delete_prefix("/"))),
        File.binread(File.join(output, URI::RFC2396_PARSER.unescape(url).delete_prefix("/")))
    end
  end


  def sample_entry
    {
      width: 800, height: 600,
      variants: [
        {path: "/a/200w.webp", width: 200, height: 150, format: :webp},
        {path: "/a/200w.png", width: 200, height: 150, format: :png},
        {path: "/a/400w.webp", width: 400, height: 300, format: :webp},
        {path: "/a/400w.png", width: 400, height: 300, format: :png}
      ]
    }
  end

  def stub_pipeline(entry)
    Object.new.tap { |stub| stub.define_singleton_method(:resolve) { |*, **| entry } }
  end

  def process(preset:)
    @runtime.process([{
      sourcePath: SOURCE,
      sourceId: "img/sample.png",
      presetName: "test",
      preset: preset,
      metadata: metadata_for(SOURCE),
      formats: [:webp],
      outputDir: "images",
      derivativeRoot: @root,
      quality: {webp: 85, png: 85}
    }]).first
  end

  def metadata_for(path)
    absolute_path = File.expand_path(path)
    @runtime.metadata([absolute_path]).fetch(absolute_path)
  end

  def output_path(variant)
    File.join(@root, variant.fetch("path").delete_prefix("/"))
  end

  def derivative_digest(output, entry)
    variant = entry.fetch(:variants).find { |candidate| candidate.fetch(:format) == :webp }
    Digest::SHA256.file(File.join(output, variant.fetch(:path).delete_prefix("/"))).hexdigest
  end

  def pipeline(output:, cache:, root: File.expand_path("fixtures", __dir__), source_globs: ["src/img/sample.png"], asset_aliases: {}, **options)
    config = Bridgetown::ImagePipeline::Config.from(
      source_globs: source_globs,
      formats: [:webp],
      output_dir: "images",
      quality: {webp: 85, png: 85},
      default_preset: :square,
      presets: {
        square: {sizes: [[96, 96]], fit: :fill},
        wide: {widths: [160], fit: :limit}
      },
      **options
    )
    Bridgetown::ImagePipeline::Pipeline.new(
      config: config,
      root_dir: root,
      output_root: output,
      cache_root: cache,
      asset_aliases: asset_aliases,
      package_json_path: File.expand_path("../package.json", __dir__)
    )
  end
end
