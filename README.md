# bridgetown-image_pipeline

Build-time responsive images for [Bridgetown](https://www.bridgetownrb.com/) 2 sites.

You keep your original images in the site source and reference them as usual. At build time
the pipeline resizes them with [Sharp](https://sharp.pixelplumbing.com/) into the widths
each usage needs, encodes WebP (or AVIF) next to the source format, and renders
`<picture>` / `srcset` markup. Nothing generated is committed: derivatives go to the build
output and to a cache directory that makes warm builds skip the encoding.

Sharp runs on [Bun](https://bun.sh) through the [bundlebun](https://github.com/yaroslav/bundlebun)
gem and [ExecJS](https://github.com/rails/execjs), so there is no Node.js involved. All image
metadata is read in one call and all missing derivatives are encoded in one batch per build.

## Installation

```ruby
# Gemfile
gem "bridgetown-image_pipeline", github: "zivotsbedou/bridgetown-image_pipeline"
gem "bundlebun"
```

Sharp comes from your site's `package.json`, pinned exactly so the output stays stable:

```sh
bin/bun add -d --exact sharp@0.35.3
```

```ruby
# config/initializers.rb
Bridgetown.configure do |config|
  init :"bridgetown-image_pipeline"
end
```

Add the cache directory to `.gitignore` (and cache it in CI to keep builds fast):

```
.image-pipeline-cache
```

## Configuration

Settings live under `image_pipeline` in `bridgetown.config.yml`:

```yaml
image_pipeline:
  source_globs:                 # which files are pipeline sources (relative to the site root)
    - "src/images/**/*.{jpg,jpeg,png,webp}"
  formats: [webp]               # modern formats added to every variant (avif, webp)
  quality: {webp: 85, jpeg: 85} # per-format encoder quality
  default_preset: content
  presets:
    content:                    # proportional resize to these widths, never enlarged
      widths: [480, 760, 1200]
      default_sizes: "(min-width: 992px) 760px, 100vw"
    avatar:                     # exact crop (centre) to these sizes
      sizes: [[96, 96], [192, 192]]
    lightbox:
      widths: [1600, 2000]
      original_format: false    # only the modern formats, no source-format variants
```

A source's public URL is its path below `src/`, so `src/images/a.jpg` is `/images/a.jpg`.
Pass root-relative paths (`/images/a.jpg`) to the helpers.

| Option | Default | Meaning |
|---|---|---|
| `source_globs` | `["src/images/**/*.{jpg,jpeg,png}"]` | Files the pipeline knows about |
| `exclude` | `[]` | Globs removed from `source_globs` |
| `formats` | `[avif, webp]` | Modern formats; a preset can override with its own `formats` |
| `quality` | `{avif: 65, webp: 88, jpeg: 88}` | Encoder quality per format |
| `output_dir` | `_bridgetown/image_pipeline` | Where derivatives go in the output |
| `cache_dir` | `.image-pipeline-cache` | Durable manifest and derivative cache |
| `presets` / `default_preset` | one `default` preset | Named resize recipes, see above |
| `auto_rewrite` | `false` | Rewrite every eligible `<img>` in rendered HTML (see below) |
| `fail_on_missing` | `false` | Raise instead of warning when a source is not in the pipeline |
| `digest` | `false` | Put derivatives under `digests/<sha256>/` for immutable caching |
| `asset_aliases_data` | none | Name of a data file mapping old source paths to renamed ones |

A preset has exactly one of `widths` (proportional, `fit: limit`) or `sizes` (exact
`[width, height]` crop, `fit: fill`). Sources smaller than a requested size skip that size;
images are never enlarged. EXIF orientation is applied before resizing.

## Helpers

```erb
<%= picture_tag "/images/portrait.jpg", preset: :content, sizes: "416px",
      alt: "Portrait", class: "rounded", width: 416, height: nil, priority: true %>
```

Renders a `<picture>` with one `<source>` per modern format and an `<img>` with the
source-format `srcset`. Any extra keyword becomes an `<img>` attribute. By default the `<img>`
gets `width`/`height` from the variant, `loading="lazy"` and `decoding="async"`; pass `nil` to
leave an attribute out, or `priority: true` for an above-the-fold image (eager, high priority).

Art direction: `art:` adds sources with a `media` query before the default ones.

```erb
<%= picture_tag "/images/narrow.jpg", preset: :content, sizes: "416px",
      art: [{media: "(min-width: 768px)", src: "/images/wide.jpg"}], alt: "" %>
```

For markup the helper can't produce, like CSS backgrounds or links to a full-size image:

```erb
<div style="background-image: url('<%= image_url "/images/card.jpg", preset: :card, width: 632, format: :webp %>')"></div>
<a href="<%= image_url "/images/scan.png", preset: :lightbox, width: 2000, format: :webp %>">…</a>
<source srcset="<%= image_srcset "/images/a.jpg", preset: :content, format: :webp %>">
```

`image_url` returns the widest variant not wider than `width` (the original URL if the source
has no variants), `image_srcset` the whole `srcset` of one format. Both default to the
source's own format. In a component, call them through `helpers.`.

## Automatic rewriting

With `auto_rewrite: true`, every `<img>` in rendered HTML whose `src` is a pipeline source is
rewritten into `<picture>` with the `default_preset` (or the preset named in its
`data-image-preset` attribute). Images inside an existing `<picture>`, with their own
`srcset`, or with a `data-no-pipeline` attribute are left alone. This suits Markdown content.

## Development

```sh
mise run setup   # Ruby, gems and Sharp
mise run test
```

## License

MIT
