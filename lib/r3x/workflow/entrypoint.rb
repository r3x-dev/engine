# frozen_string_literal: true

module R3x
  module Workflow
    module Entrypoint
      extend self

      def boot_server!
        return unless R3x::Env.fetch_boolean("R3X_JOBS_IN_PUMA", true)

        error = GoodJobPool.capacity_error(GoodJobPool.puma_connections)
        raise ArgumentError, error if error

        Boot.load_and_schedule!
      end

      def start_jobs!
        Boot.load_and_schedule!
        JobsCli.start(ARGV)
      end

      def start_jobs_worker!
        Boot.load!
        GoodJob.configuration.options[:cron] = {}
        JobsCli.start(ARGV)
      end

      def start_jobs_scheduler!
        Boot.load_and_schedule!
        # A scheduler enqueues cron jobs and leaves execution to the worker.
        JobsCli.start([*ARGV, "--threads=0", "--max-cache=0", "--poll-interval=-1", "--subprocesses=0", "--queues=+"])
      end
    end
  end
end
