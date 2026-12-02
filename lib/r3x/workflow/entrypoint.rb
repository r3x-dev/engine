# frozen_string_literal: true

module R3x
  module Workflow
    module Entrypoint
      extend self

      def boot_server!
        return unless R3x::Env.fetch_boolean("R3X_JOBS_IN_PUMA", true)

        Boot.load_and_schedule!
      end

      def start_jobs!
        Boot.load_and_schedule!
        GoodJob::CLI.start(ARGV)
      end

      def start_jobs_worker!
        Boot.load!
        GoodJob.configuration.options[:cron] = {}
        GoodJob::CLI.start(ARGV)
      end

      def start_jobs_scheduler!
        Boot.load_and_schedule!
        # A scheduler enqueues cron jobs and leaves execution to the worker.
        GoodJob::CLI.start([*ARGV, "--threads=0", "--max-cache=0", "--poll-interval=-1", "--subprocesses=0", "--queues=+"])
      end
    end
  end
end
