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
          Boot.load_and_schedule! if @schedule
          super
        end
      end
    end
  end
end
