# frozen_string_literal: true

require "test_helper"
require "open3"
require "tmpdir"

class FlightdeckAuthTest < ActiveSupport::TestCase
  test "blank auth setting keeps the production jobs dashboard protected" do
    script = <<~RUBY
      require "./config/environment"

      response = Rack::MockRequest.new(Rails.application).get("/ops/jobs", "HTTP_HOST" => "example.test")
      puts response.status, response["WWW-Authenticate"]
    RUBY

    Dir.mktmpdir do |directory|
      env = {
        "RAILS_ENV"               => "production",
        "R3X_RUNTIME_PROFILE"     => "web",
        "R3X_SKIP_VAULT_ENV_LOAD" => "true",
        "R3X_DATABASE_URL"        => nil,
        "R3X_DATABASE_PATH"       => File.join(directory, "unused.sqlite3"),
        "SECRET_KEY_BASE"         => "flightdeck-auth-test-secret",
        "FLIGHTDECK_AUTH_ENABLED" => "",
        "FLIGHTDECK_USERNAME"     => "ops",
        "FLIGHTDECK_PASSWORD"     => "flightdeck-auth-test-password",
      }
      output, errors, status = Open3.capture3(env, RbConfig.ruby, "-e", script, chdir: Rails.root.to_s)

      http_status, challenge = output.lines.last(2).map(&:strip)

      assert_predicate status, :success?, "#{output}\n#{errors}"
      assert_equal "401", http_status
      assert_match(/\ABasic\s/i, challenge)
    end
  end
end
