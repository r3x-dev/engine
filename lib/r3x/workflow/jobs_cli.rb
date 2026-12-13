# frozen_string_literal: true

require "good_job/cli"

module R3x
  module Workflow
    class JobsCli < GoodJob::CLI
      def initialize(args = [], options = {}, config = {})
        @schedule = config[:schedule]
        super
      end

      no_commands do
        def start
          configuration = GoodJob::Configuration.new(GoodJob.configuration.options.merge(options.symbolize_keys))
          required = GoodJobPool.required_connections(configuration, fork_workers: true)
          error = GoodJobPool.capacity_error(required)
          raise Thor::Error, error if error

          GoodJobSchema.verify_worker! if GoodJobPool.execution_threads(configuration).positive?
          if @schedule
            Boot.load_and_schedule!
            # In cluster mode GoodJob's supervisor owns the subprocess health checks.
            unless configuration.cluster?
              Rails.configuration.good_job.probe_app = GoodJob::ProbeServer::HealthcheckMiddleware.new(ScheduleProbe)
            end
          end
          super
        end
      end
    end
  end
end
