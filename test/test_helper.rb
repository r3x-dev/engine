# frozen_string_literal: true

ENV["RAILS_ENV"] ||= "test"
ENV["R3X_LOG_FORMAT"] = "json"
require_relative "../config/environment"
require "webmock"
require "httpx/adapters/webmock"
require "rails/test_help"
require "webmock/minitest"
require_relative "support/dashboard_job_rows"
require_relative "support/dashboard_workflow_job"
require_relative "support/dashboard_test_workflows"
require_relative "support/vault_test_helpers"
require_relative "support/test_db_cleanup"
require_relative "support/test_env_helpers"

WebMock.disable_net_connect!

module ActiveSupport
  class TestCase
    include TestEnvHelpers

    # Add more helper methods to be used by all tests here...
    # The suite stays serial on purpose because tests share Solid Queue tables.

    def capture_logged_output
      io = StringIO.new
      original_logger = Rails.logger
      original_active_job_logger = ActiveJob::Base.logger
      original_active_record_logger = ActiveRecord::Base.logger
      test_logger = ActiveSupport::TaggedLogging.new(
        ActiveSupport::Logger.new(io).tap do |logger|
          logger.formatter = R3x::Log::JsonFormatter.new
        end,
      )

      Rails.logger = test_logger
      ActiveJob::Base.logger = test_logger
      ActiveRecord::Base.logger = test_logger
      yield
      io.string
    ensure
      Rails.logger = original_logger
      ActiveJob::Base.logger = original_active_job_logger
      ActiveRecord::Base.logger = original_active_record_logger
    end
  end
end

require "mocha/minitest"
