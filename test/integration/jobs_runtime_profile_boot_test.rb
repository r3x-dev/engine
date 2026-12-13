# frozen_string_literal: true

require "test_helper"
require "multi_json"
require "open3"
require "shellwords"
require "tmpdir"

class JobsRuntimeProfileBootTest < ActiveSupport::TestCase
  test "worker sizing from dotenv is reflected in GoodJob and the database pool" do
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, ".env"), "JOB_THREADS=12\nJOB_CONCURRENCY=2\n")
      script = <<~RUBY
        require #{Rails.root.join("config/environment").to_s.inspect}
        puts [GoodJob.configuration.threads, GoodJob.configuration.subprocesses, ActiveRecord::Base.connection_pool.size].join(",")
      RUBY

      output, status = Open3.capture2e({
        "RAILS_ENV"               => "test",
        "R3X_RUNTIME_PROFILE"     => "jobs",
        "R3X_SKIP_VAULT_ENV_LOAD" => "true",
        "RAILS_MAX_THREADS"       => "5",
        "JOB_THREADS"             => nil,
        "JOB_CONCURRENCY"         => nil,
        "GOOD_JOB_QUEUES"         => nil,
      }, RbConfig.ruby, "-e", script, chdir: directory)

      assert_predicate status, :success?, output
      assert_equal "12,2,14", output.lines.last.strip
    end
  end

  test "worker rejects CLI threads that exceed its database pool" do
    output, status = start_worker(ActiveRecord::Base.connection_db_config.url)

    assert_not_predicate status, :success?, output
    assert_includes output, "GoodJob needs 14 database connections"
  end

  test "worker accepts CLI thread sizing with an unlimited database pool" do
    url = URI.parse(ActiveRecord::Base.connection_db_config.url)
    options = URI.decode_www_form(url.query.to_s).to_h
    url.query = URI.encode_www_form(options.merge("max_connections" => "-1"))

    output, status = start_worker(url.to_s)

    assert_predicate status, :success?, output
  end

  test "worker rejects a database without the GoodJob schema before polling" do
    url = URI.parse(ActiveRecord::Base.connection_db_config.url)
    options = URI.decode_www_form(url.query.to_s).to_h
    url.query = URI.encode_www_form(options.merge("max_connections" => "-1", "schema_search_path" => "pg_catalog"))

    output, status = start_worker(url.to_s)

    assert_not_predicate status, :success?, output
    assert_includes output, "good_job"
    assert_not_includes output, "GoodJob background task failed"
  end

  test "production jobs profile boots workflow runtime without loading web classes" do
    script = <<~RUBY
      require "multi_json"
      require #{Rails.root.join("config/environment").to_s.inspect}

      R3x::Workflow::Boot.load!

      puts MultiJSON.generate(
        api_only: Rails.application.config.api_only,
        runtime_profile: R3x::RuntimeProfile.current,
        workflow_base: defined?(R3x::Workflow::Base),
        workflow_entrypoint: defined?(R3x::Workflow::Entrypoint),
        registered_workflow: R3x::Workflow::Registry.fetch("test_workflow").name,
        routes_reloader_paths: Rails.application.routes_reloader.paths.map(&:to_s),
        puma: defined?(Puma),
        web_controller: defined?(R3x::WebController),
        dashboard: defined?(R3x::Dashboard),
        workflow_cli: defined?(R3x::Workflow::Cli)
      )
    RUBY

    output = run_command(script)
    payload = MultiJSON.parse(output.lines.last)

    assert_equal "jobs", payload.fetch("runtime_profile")
    assert payload.fetch("api_only")
    assert_equal "constant", payload.fetch("workflow_base")
    assert_equal "constant", payload.fetch("workflow_entrypoint")
    assert_equal "Workflows::TestWorkflow", payload.fetch("registered_workflow")
    assert_not_includes payload.fetch("routes_reloader_paths"), Rails.root.join("config/routes.rb").to_s
    assert_nil payload.fetch("puma")
    assert_nil payload["web_controller"]
    assert_nil payload["dashboard"]
    assert_nil payload["workflow_cli"]
  end

  private

  def start_worker(database_url)
    Open3.capture2e({
      "RAILS_ENV"               => "test",
      "R3X_SKIP_VAULT_ENV_LOAD" => "true",
      "R3X_WORKFLOW_PATHS"      => Rails.root.join("test/fixtures/workflows").to_s,
      "R3X_TEST_DATABASE_URL"   => database_url,
      "RAILS_MAX_THREADS"       => "5",
      "JOB_THREADS"             => "3",
      "JOB_CONCURRENCY"         => "1",
    }, "bin/jobs-worker", "start", "--threads=12", "--queues=pool_validation_test", "--idle-timeout=1")
  end

  def run_command(script)
    env = {
      "RAILS_ENV"               => "production",
      "R3X_DATABASE_URL"        => ActiveRecord::Base.connection_db_config.url,
      "R3X_RUNTIME_PROFILE"     => "jobs",
      "R3X_SKIP_VAULT_ENV_LOAD" => "true",
      "R3X_WORKFLOW_PATHS"      => Rails.root.join("test/fixtures/workflows").to_s,
      "SECRET_KEY_BASE"         => "jobs-runtime-profile-test-secret",
    }

    env_string = env.map { |key, value| "#{key}=#{Shellwords.escape(value)}" }.join(" ")
    command = %(#{env_string} bundle exec ruby -e #{Shellwords.escape(script)})
    output = `#{command}`

    assert_predicate $?, :success?, "jobs runtime boot command failed: #{output}"
    output
  end
end
