# frozen_string_literal: true

require "json"
require "open3"

RUBY_ARG = /\A[ \t]*ARG[ \t]+RUBY_VERSION\b/i
DHI_BASE = /\A[ \t]*FROM[ \t]+(?:--platform=\S+[ \t]+)?dhi\.io\/ruby(?=[:@ \t])/i
DIGEST = /sha256:[a-f0-9]{64}/

def ruby_inputs(contents)
  contents.lines(chomp: true).grep(Regexp.union(RUBY_ARG, DHI_BASE))
end

def resolve_digest(image)
  metadata, status = Open3.capture2("docker", "buildx", "imagetools", "inspect", image, "--format", "{{json .Manifest}}")
  abort "Could not resolve #{image}" unless status.success?

  manifest = JSON.parse(metadata)
  digest = manifest["digest"] if manifest.is_a?(Hash)
  abort "Invalid digest for #{image}" unless digest.is_a?(String) && /\A#{DIGEST}\z/.match?(digest)

  digest
rescue JSON::ParserError
  abort "Invalid manifest for #{image}"
end

dockerfile = "Dockerfile"
contents = File.read(dockerfile)
mode = ARGV.first

if mode == "changed"
  puts(ruby_inputs(contents) != ruby_inputs($stdin.read))
  exit
end

abort "Usage: ruby ruby_image_pins.rb {changed|check|sync}" unless %w[check sync].include?(mode)

inputs = ruby_inputs(contents)
versions = inputs.grep(RUBY_ARG)
version = versions.first.to_s[/\AARG RUBY_VERSION=(\d+\.\d+\.\d+)\z/, 1]
abort "Dockerfile must contain exactly one ARG RUBY_VERSION=x.y.z." unless versions.one? && version

updated = contents.dup
{"-dev" => "build-base", "" => "runtime"}.each do |suffix, stage|
  reference = "dhi.io/ruby:$RUBY_VERSION-debian13#{suffix}"
  pattern = /\AFROM #{Regexp.escape(reference)}@(#{DIGEST}) AS #{stage}\z/
  lines = inputs.grep(pattern)
  abort "Dockerfile must contain exactly one pinned DHI #{stage} image." unless lines.one?

  line = lines.first
  pinned = line[pattern, 1]
  image = "dhi.io/ruby:#{version}-debian13#{suffix}"
  digest = resolve_digest(image)
  next if pinned == digest

  abort "#{image} is pinned to #{pinned}, expected #{digest}" if mode == "check"

  updated.sub!(line) { line.sub(pinned, digest) }
end

File.write(dockerfile, updated) if mode == "sync" && updated != contents
