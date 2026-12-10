# frozen_string_literal: true

require "test_helper"

class DatabaseConfigTest < ActiveSupport::TestCase
  test "uses enough connections for GoodJob worker threads" do
    Rails.stubs(:env).returns(ActiveSupport::EnvironmentInquirer.new("production"))
    R3x::RuntimeProfile.stubs(:current).returns("jobs")
    GoodJob.configuration.stubs(:threads).returns(4)

    with_env("RAILS_MAX_THREADS" => "1", "R3X_JOBS_IN_PUMA" => "false", "R3X_DATABASE_URL" => "postgres://localhost/r3x") do
      production = database_config.fetch("production")

      assert_equal 7, production.fetch("primary").fetch("max_connections")
    end
  end

  test "sizes the jobs pool for the largest subprocess queue group" do
    R3x::RuntimeProfile.stubs(:current).returns("jobs")

    with_env("RAILS_MAX_THREADS" => "1", "GOOD_JOB_QUEUES" => "first:3;second:4|third:5") do
      assert_equal 10, database_config.fetch("development").fetch("primary").fetch("max_connections")
    end
  end

  test "reserves connections for both Puma and GoodJob in the combined server" do
    GoodJob.configuration.stubs(:threads).returns(4)

    with_env("RAILS_MAX_THREADS" => "7", "R3X_JOBS_IN_PUMA" => nil) do
      development = database_config.fetch("development")

      assert_equal 14, development.fetch("primary").fetch("max_connections")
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

  private

  def database_config
    Rails.application.config.database_configuration
  end
end
