# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "shellwords"
require "securerandom"

class WorkflowBootTest < ActiveSupport::TestCase
  test "combined Puma checks the effective pool size from the database URL" do
    database_url = URI.parse(ActiveRecord::Base.connection_db_config.url)
    options = URI.decode_www_form(database_url.query.to_s).to_h
    command = %(bundle exec ruby -e 'require "./config/environment"; Rails.application.load_server' 2>&1)
    env = {
      "RAILS_ENV"               => "production",
      "R3X_JOBS_IN_PUMA"        => "true",
      "R3X_SKIP_VAULT_ENV_LOAD" => "true",
      "R3X_WORKFLOW_PATHS"      => Rails.root.join("test/fixtures/workflows").to_s,
      "RAILS_MAX_THREADS"       => "1",
      "GOOD_JOB_QUEUES"         => "one:2;two:2",
    }

    database_url.query = URI.encode_www_form(options.merge("max_connections" => "2"))
    output = run_command(command, env: env.merge("R3X_DATABASE_URL" => database_url.to_s))

    assert_not_predicate $?, :success?, output
    assert_includes output, "GoodJob needs 8 database connections"

    database_url.query = URI.encode_www_form(options.merge("max_connections" => "8"))
    output = run_command(command, env: env.merge("R3X_DATABASE_URL" => database_url.to_s))

    assert_predicate $?, :success?, output
  end

  test "production web profile renders the dashboard" do
    # Rails test helpers load flash support, so render in a fresh process.
    script = <<~'RUBY'
      response = Rack::MockRequest.new(Rails.application).get("/")
      abort "Expected GET / to return 200, got #{response.status}" unless response.status == 200
    RUBY

    output = run_command("bin/rails runner #{Shellwords.escape(script)} 2>&1", env: {
      "RAILS_ENV"               => "production",
      "R3X_RUNTIME_PROFILE"     => "web",
      "R3X_SKIP_VAULT_ENV_LOAD" => "true",
    })

    assert_predicate $?, :success?, output
  end

  test "server hook does not load workflows when Puma is web-only" do
    script_path = Rails.root.join("tmp/server_hook_test_#{SecureRandom.hex(4)}.rb")
    idle_marker_path = Rails.root.join("tmp/server_idle_#{SecureRandom.hex(4)}.txt")
    load_marker_path = Rails.root.join("tmp/server_load_#{SecureRandom.hex(4)}.txt")
    unexpected_schedule_marker_path = Rails.root.join("tmp/server_unexpected_schedule_#{SecureRandom.hex(4)}.txt")
    FileUtils.mkdir_p(script_path.dirname)
    File.write(script_path, <<~RUBY)
      require_relative "../config/environment"
      abort "Web profile did not load Puma" unless defined?(Puma)
      require_relative "../test/support/test_env_helpers"
      extend TestEnvHelpers

      module R3x
        module Workflow
          module Boot
            class << self
              def load_and_schedule!(*args, **kwargs)
                File.write(#{unexpected_schedule_marker_path.to_s.inspect}, "1")
              end

              def load!(*args, **kwargs)
                File.write(#{load_marker_path.to_s.inspect}, "1")
              end
            end
          end
        end
      end

      with_env("R3X_WORKFLOW_PATHS" => nil) { Rails.application.load_server }
      File.write(#{idle_marker_path.to_s.inspect}, "1")
    RUBY

    command_output = run_command(
      "bundle exec ruby #{Shellwords.escape(script_path.to_s)} 2>&1",
      env: { "RAILS_ENV" => "production", "R3X_RUNTIME_PROFILE" => "web", "R3X_JOBS_IN_PUMA" => "false" },
    )

    assert_predicate $?, :success?, "server hook command failed: #{command_output}"
    assert_path_exists idle_marker_path, "expected server hook script to finish: #{command_output}"
    refute_path_exists load_marker_path, "expected server hook not to call load!: #{command_output}"
    refute_path_exists unexpected_schedule_marker_path, "expected server hook not to call load_and_schedule!: #{command_output}"
  ensure
    FileUtils.rm_f(script_path) if script_path
    FileUtils.rm_f(idle_marker_path) if idle_marker_path
    FileUtils.rm_f(load_marker_path) if load_marker_path
    FileUtils.rm_f(unexpected_schedule_marker_path) if unexpected_schedule_marker_path
  end

  test "server hook loads and schedules workflows when Puma uses its default role" do
    script_path = Rails.root.join("tmp/combined_server_hook_test_#{SecureRandom.hex(4)}.rb")
    idle_marker_path = Rails.root.join("tmp/combined_server_idle_#{SecureRandom.hex(4)}.txt")
    load_marker_path = Rails.root.join("tmp/combined_server_unexpected_load_#{SecureRandom.hex(4)}.txt")
    schedule_marker_path = Rails.root.join("tmp/combined_server_schedule_#{SecureRandom.hex(4)}.txt")
    FileUtils.mkdir_p(script_path.dirname)
    File.write(script_path, <<~RUBY)
      require_relative "../config/environment"

      module R3x
        module Workflow
          module Boot
            class << self
              def load!(*args, **kwargs)
                File.write(#{load_marker_path.to_s.inspect}, "1")
              end

              def load_and_schedule!(*args, **kwargs)
                File.write(#{schedule_marker_path.to_s.inspect}, "1")
              end
            end
          end
        end
      end

      Rails.application.load_server
      File.write(#{idle_marker_path.to_s.inspect}, "1")
    RUBY

    command_output = run_command(
      "bundle exec ruby #{Shellwords.escape(script_path.to_s)} 2>&1",
      env: { "RAILS_ENV" => "production" },
    )

    assert_predicate $?, :success?, "server hook command failed: #{command_output}"
    assert_path_exists idle_marker_path, "expected server hook script to finish: #{command_output}"
    refute_path_exists load_marker_path, "expected combined server hook not to call load! directly: #{command_output}"
    assert_path_exists schedule_marker_path, "expected combined server hook to call load_and_schedule!: #{command_output}"
  ensure
    FileUtils.rm_f(script_path) if script_path
    FileUtils.rm_f(idle_marker_path) if idle_marker_path
    FileUtils.rm_f(load_marker_path) if load_marker_path
    FileUtils.rm_f(schedule_marker_path) if schedule_marker_path
  end

  test "jobs entrypoint loads and schedules workflows before the GoodJob CLI starts" do
    script_path = Rails.root.join("tmp/jobs_entrypoint_test_#{SecureRandom.hex(4)}.rb")
    cli_marker_path = Rails.root.join("tmp/jobs_cli_#{SecureRandom.hex(4)}.txt")
    load_marker_path = Rails.root.join("tmp/jobs_load_#{SecureRandom.hex(4)}.txt")
    schedule_marker_path = Rails.root.join("tmp/jobs_schedule_#{SecureRandom.hex(4)}.txt")
    FileUtils.mkdir_p(script_path.dirname)
    File.write(script_path, <<~RUBY)
      ENV["R3X_RUNTIME_PROFILE"] = "jobs"
      require_relative "../config/environment"
      require "good_job/cli"
      abort "Jobs profile loaded Puma" if defined?(Puma)

      module R3x
        module Workflow
          module Boot
            class << self
              def load!(*args, **kwargs)
                File.write(#{load_marker_path.to_s.inspect}, "1")
              end

              def load_and_schedule!(*args, **kwargs)
                File.write(#{schedule_marker_path.to_s.inspect}, "1")
              end
            end
          end
        end
      end

      class GoodJob::CLI
        def self.start(argv)
          abort "Expected workflows to be scheduled before starting the CLI" unless File.exist?(#{schedule_marker_path.to_s.inspect})
          abort "Expected the CLI to receive the entrypoint arguments" unless argv == %w[start --threads=2]
          File.write(#{cli_marker_path.to_s.inspect}, "1")
        end
      end

      load "bin/jobs"
    RUBY

    command_output = run_command(
      "bundle exec ruby #{Shellwords.escape(script_path.to_s)} start --threads=2 2>&1",
      env: { "RAILS_ENV" => "production", "R3X_JOBS_IN_PUMA" => nil },
    )

    assert_predicate $?, :success?, "jobs command failed: #{command_output}"
    assert_path_exists cli_marker_path, "expected jobs entrypoint to start cli: #{command_output}"
    refute_path_exists load_marker_path, "expected jobs entrypoint not to call load! directly: #{command_output}"
  ensure
    FileUtils.rm_f(script_path) if script_path
    FileUtils.rm_f(cli_marker_path) if cli_marker_path
    FileUtils.rm_f(load_marker_path) if load_marker_path
    FileUtils.rm_f(schedule_marker_path) if schedule_marker_path
  end

  test "application boot does not load ruby_llm when llm client is unused" do
    script_path = Rails.root.join("tmp/lazy_llm_boot_test_#{SecureRandom.hex(4)}.rb")
    marker_path = Rails.root.join("tmp/lazy_llm_boot_#{SecureRandom.hex(4)}.txt")
    FileUtils.mkdir_p(script_path.dirname)
    File.write(script_path, <<~RUBY)
      require_relative "../config/environment"

      loaded = $LOADED_FEATURES.any? { |feature| feature.include?("/ruby_llm") }
      File.write(#{marker_path.to_s.inspect}, loaded ? "loaded" : "unloaded")
    RUBY

    command_output = run_command(
      "bundle exec ruby #{Shellwords.escape(script_path.to_s)} 2>&1",
      env: {
        "RAILS_ENV"               => "production",
        "R3X_SKIP_VAULT_ENV_LOAD" => "true",
        "R3X_JOBS_IN_PUMA"        => nil,
      },
    )

    assert_predicate $?, :success?, "boot command failed: #{command_output}"
    assert_equal "unloaded", File.read(marker_path)
  ensure
    FileUtils.rm_f(script_path) if script_path
    FileUtils.rm_f(marker_path) if marker_path
  end

  private

  def run_command(command, env: {}, inject_production_secret: true)
    env = if inject_production_secret && env["RAILS_ENV"] == "production"
      {
        "SECRET_KEY_BASE"  => "workflow-boot-test-secret",
        "R3X_DATABASE_URL" => ActiveRecord::Base.connection_db_config.url,
      }.merge(env.compact)
    else
      env.compact
    end

    env_string = env.map { |key, value| "#{key}=#{Shellwords.escape(value)}" }.join(" ")
    full_command = [env_string, command].reject(&:blank?).join(" ")

    `#{full_command}`
  end
end
