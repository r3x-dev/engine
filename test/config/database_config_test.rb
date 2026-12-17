# frozen_string_literal: true

require "test_helper"

class DatabaseConfigTest < ActiveSupport::TestCase
  test "uses enough connections for GoodJob worker threads" do
    Rails.stubs(:env).returns(ActiveSupport::EnvironmentInquirer.new("production"))
    R3x::RuntimeProfile.stubs(:current).returns("jobs")
    GoodJob.configuration.stubs(:threads).returns(4)

    with_env("RAILS_MAX_THREADS" => "1", "R3X_JOBS_IN_PUMA" => "false", "R3X_DATABASE_URL" => "postgres://localhost/r3x") do
      production = database_config.fetch("production")

      assert_equal 6, production.fetch("primary").fetch("max_connections")
    end
  end

  test "sizes the jobs pool for the largest subprocess queue group" do
    R3x::RuntimeProfile.stubs(:current).returns("jobs")

    with_env("RAILS_MAX_THREADS" => "1", "GOOD_JOB_QUEUES" => "first:3;second:4|third:5") do
      assert_equal 9, database_config.fetch("development").fetch("primary").fetch("max_connections")
    end
  end

  test "reserves connections for both Puma and GoodJob in the combined server" do
    GoodJob.configuration.stubs(:threads).returns(4)

    with_env("RAILS_MAX_THREADS" => "7", "R3X_JOBS_IN_PUMA" => nil) do
      development = database_config.fetch("development")

      assert_equal 13, development.fetch("primary").fetch("max_connections")
    end
  end

  test "uses only the web pool for standalone Puma" do
    with_env("RAILS_MAX_THREADS" => nil, "R3X_JOBS_IN_PUMA" => "false") do
      development = database_config.fetch("development")

      assert_equal 5, development.fetch("primary").fetch("max_connections")
    end
  end

  test "uses only the base pool for the workflow CLI" do
    R3x::RuntimeProfile.stubs(:current).returns("workflow_cli")

    with_env("RAILS_MAX_THREADS" => nil, "R3X_JOBS_IN_PUMA" => nil) do
      development = database_config.fetch("development")

      assert_equal 5, development.fetch("primary").fetch("max_connections")
    end
  end

  test "uses separate PostgreSQL databases for development and tests by default" do
    with_env("R3X_TEST_DATABASE_URL" => nil) do
      databases = ActiveRecord::DatabaseConfigurations.new(database_config)
      development = databases.configs_for(env_name: "development", name: "primary")
      test = databases.configs_for(env_name: "test", name: "primary")

      assert_equal "postgresql", development.adapter
      assert_equal "postgresql", test.adapter
      assert_not_equal development.database, test.database
    end
  end

  test "uses the explicit PostgreSQL test database URL" do
    url = "postgresql://r3x:secret@127.0.0.1:5432/r3x_test"

    with_env("R3X_TEST_DATABASE_URL" => url) do
      databases = ActiveRecord::DatabaseConfigurations.new(database_config)
      test_database = databases.configs_for(env_name: "test", name: "primary")

      assert_equal url, test_database.url
      assert_not test_database.configuration_hash.key?(:sslmode)
    end
  end

  test "does not expose credentials in malformed database URL errors" do
    { "test" => "R3X_TEST_DATABASE_URL", "production" => "R3X_DATABASE_URL" }.each do |env, key|
      Rails.stubs(:env).returns(ActiveSupport::EnvironmentInquirer.new(env))

      with_env(key => "postgresql://user:private-password@localhost:bad/db") do
        error = assert_raises(ArgumentError) { database_config }

        assert_includes error.message, key
        assert_not_includes error.full_message, "private-password"
      end
    end
  end

  test "requires an explicit production database URL" do
    Rails.stubs(:env).returns(ActiveSupport::EnvironmentInquirer.new("production"))

    with_env("R3X_DATABASE_URL" => " ", "DATABASE_URL" => "postgresql://localhost/r3x") do
      error = assert_raises(ArgumentError) { database_config }

      assert_includes error.message, "Missing R3X_DATABASE_URL"
    end
  end

  test "rejects a production database URL for another adapter" do
    Rails.stubs(:env).returns(ActiveSupport::EnvironmentInquirer.new("production"))

    ["sqlite3:storage/production.sqlite3", "postgresql://localhost/r3x?adapter=sqlite3"].each do |url|
      with_env("R3X_DATABASE_URL" => url) do
        error = assert_raises(ArgumentError) { database_config }

        assert_includes error.message, "R3X_DATABASE_URL must be a PostgreSQL URL"
      end
    end
  end

  test "production ignores the test database URL and leaves TLS defaults to libpq" do
    Rails.stubs(:env).returns(ActiveSupport::EnvironmentInquirer.new("production"))

    with_env("R3X_DATABASE_URL" => "postgresql://localhost/r3x", "R3X_TEST_DATABASE_URL" => "postgresql://localhost:bad/test") do
      databases = ActiveRecord::DatabaseConfigurations.new(database_config)
      production = databases.configs_for(env_name: "production", name: "primary")

      assert_not production.configuration_hash.key?(:sslmode)
    end
  end

  test "sets PostgreSQL session defaults for standalone web" do
    with_env("R3X_JOBS_IN_PUMA" => "false") do
      primary = database_config.fetch("development").fetch("primary")

      assert_equal "r3x-web", primary.fetch("application_name")
      assert_equal(
        { "idle_in_transaction_session_timeout" => "60s", "statement_timeout" => "15s" },
        primary.fetch("variables"),
      )
    end
  end

  test "omits statement_timeout outside standalone web while keeping idle timeout and profile application_name" do
    {
      "web"          => "r3x-web",
      "jobs"         => "r3x-jobs",
      "workflow_cli" => "r3x-workflow-cli",
    }.each do |profile, expected_name|
      R3x::RuntimeProfile.stubs(:current).returns(profile)

      with_env("R3X_JOBS_IN_PUMA" => nil) do
        primary = database_config.fetch("development").fetch("primary")

        assert_equal expected_name, primary.fetch("application_name")
        assert_equal({ "idle_in_transaction_session_timeout" => "60s" }, primary.fetch("variables"))
      end
    end
  end

  test "allows R3X_DATABASE_URL query parameters to override application_name" do
    Rails.stubs(:env).returns(ActiveSupport::EnvironmentInquirer.new("production"))
    R3x::RuntimeProfile.stubs(:current).returns("jobs")

    with_env("R3X_DATABASE_URL" => "postgresql://localhost/r3x?application_name=r3x-scheduler") do
      databases = ActiveRecord::DatabaseConfigurations.new(database_config)
      production = databases.configs_for(env_name: "production", name: "primary")

      assert_equal "r3x-scheduler", production.configuration_hash.fetch(:application_name)
    end
  end

  test "applies the idle transaction timeout to PostgreSQL connections" do
    ActiveRecord::Base.with_connection do |connection|
      assert_equal "1min", connection.select_value("SHOW idle_in_transaction_session_timeout")
    end
  end

  private

  def database_config
    Rails.application.config.database_configuration
  end
end
