# frozen_string_literal: true

module R3x
  module GoodJobPool
    def self.puma_threads
      Integer(ENV.fetch("RAILS_MAX_THREADS", 3))
    end

    def self.puma_connections(threads = puma_threads)
      threads + required_connections(GoodJob.configuration, fork_workers: false)
    end

    def self.required_connections(configuration, fork_workers:)
      pools = fork_workers && configuration.cluster? ? configuration.subprocess_configs : [configuration]
      # GoodJob needs connections for the shared executor and LISTEN/NOTIFY.
      pools.map { |pool| execution_threads(pool) }.max + GoodJob::SharedExecutor::MAX_THREADS
    end

    def self.execution_threads(configuration)
      configuration.flattened_queue_string.split(";").sum do |group|
        group.split(":")[1].presence&.to_i || configuration.threads
      end
    end

    def self.capacity_error(required)
      available = ActiveRecord::Base.connection_pool.size
      return if available.nil? || available >= required

      "GoodJob needs #{required} database connections per process for this configuration, but the pool has #{available}. " \
        "Increase the database pool or lower the thread counts."
    end
  end
end
