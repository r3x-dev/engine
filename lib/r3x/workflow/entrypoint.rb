# frozen_string_literal: true

module R3x
  module Workflow
    module Entrypoint
      extend self

      def boot_server!
        return unless R3x::Env.fetch_boolean("R3X_JOBS_IN_PUMA", true)

        config = Puma.cli_config if defined?(Puma.cli_config)
        threads = config ? config.options[:max_threads] : GoodJobPool.puma_threads
        error = GoodJobPool.capacity_error(GoodJobPool.puma_connections(threads))
        raise ArgumentError, error if error

        GoodJobSchema.verify_worker!
        Boot.load_and_schedule!
      end

      def start_jobs!
        JobsCli.start(ARGV, schedule: true)
      end

      def start_jobs_worker!
        Boot.load!
        GoodJob.configuration.options[:cron] = {}
        JobsCli.start(ARGV)
      end

      def start_jobs_scheduler!
        # A scheduler enqueues cron jobs and leaves execution to the worker.
        arguments = [*ARGV, "--threads=0", "--max-cache=0", "--poll-interval=-1", "--subprocesses=0", "--queues=+"]
        JobsCli.start(arguments, schedule: true)
      end
    end
  end
end
