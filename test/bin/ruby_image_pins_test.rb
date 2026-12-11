# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "open3"
require "tmpdir"

class RubyImagePinsTest < Minitest::Test
  SCRIPT = File.expand_path("../../.github/scripts/ruby_image_pins.rb", __dir__)
  DEV = "sha256:#{"a" * 64}".freeze
  RUNTIME = "sha256:#{"b" * 64}".freeze
  NEW_DIGEST = "sha256:#{"c" * 64}".freeze

  def setup
    @directory = Dir.mktmpdir("r3x-ruby-pins")
    @dockerfile = File.join(@directory, "Dockerfile")
    @contents = <<~DOCKERFILE
      ARG RUBY_VERSION=4.0.10
      FROM dhi.io/ruby:$RUBY_VERSION-debian13-dev@#{DEV} AS build-base
      FROM dhi.io/ruby:$RUBY_VERSION-debian13@#{RUNTIME} AS runtime
    DOCKERFILE
    File.write(@dockerfile, @contents)
    docker = File.join(@directory, "docker")
    File.write(docker, <<~'SH')
      #!/bin/sh
      case "$4" in
        dhi.io/ruby:4.0.10-debian13-dev) digest="$FIXTURE_DEV" ;;
        dhi.io/ruby:4.0.10-debian13) digest="$FIXTURE_RUNTIME" ;;
        *) exit 2 ;;
      esac
      [ -n "$digest" ] || exit 1
      printf '{"digest":"%s"}\n' "$digest"
    SH
    File.chmod(0o755, docker)
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def test_check_accepts_both_current_pins_without_writing
    _, error, status = run_pins("check")

    assert_predicate status, :success?, error
    assert_equal @contents, File.read(@dockerfile)
  end

  def test_check_rejects_a_stale_runtime_pin_at_the_same_ruby_version
    _, error, status = run_pins("check", runtime: NEW_DIGEST)

    assert_equal 1, status.exitstatus
    assert_includes error, "dhi.io/ruby:4.0.10-debian13 is pinned to #{RUNTIME}, expected #{NEW_DIGEST}"
    assert_equal @contents, File.read(@dockerfile)
  end

  def test_sync_keeps_both_old_pins_when_the_second_manifest_is_unavailable
    _, error, status = run_pins("sync", dev: NEW_DIGEST, runtime: "")

    assert_equal 1, status.exitstatus
    assert_includes error, "Could not resolve dhi.io/ruby:4.0.10-debian13"
    assert_equal @contents, File.read(@dockerfile)
  end

  def test_sync_can_update_one_pin_when_both_manifests_are_available
    _, error, status = run_pins("sync", dev: NEW_DIGEST)

    assert_predicate status, :success?, error
    assert_equal @contents.sub(DEV, NEW_DIGEST), File.read(@dockerfile)
  end

  def test_changed_ignores_unrelated_dockerfile_changes_and_detects_a_pin_change
    output, error, status = run_pins("changed", previous: @contents + "ARG DPRINT_VERSION=0.1.0\n")

    assert_predicate status, :success?, error
    assert_equal "false\n", output

    output, error, status = run_pins("changed", previous: @contents.sub(DEV, NEW_DIGEST))

    assert_predicate status, :success?, error
    assert_equal "true\n", output
  end

  private

  def run_pins(mode, dev: DEV, runtime: RUNTIME, previous: "")
    env = { "PATH" => @directory + File::PATH_SEPARATOR + ENV.fetch("PATH"), "FIXTURE_DEV" => dev, "FIXTURE_RUNTIME" => runtime }
    Open3.capture3(env, RbConfig.ruby, SCRIPT, mode, chdir: @directory, stdin_data: previous)
  end
end
