# frozen_string_literal: true

module R3x
  module GoodJobPool
    def self.puma_threads
      Integer(ENV.fetch("RAILS_MAX_THREADS", 3))
    end

    def self.puma_connections
      puma_threads + required_connections(GoodJob.configuration, fork_workers: false)
    end

    def self.required_connections(configuration, fork_workers:)
      if fork_workers && configuration.cluster?
        return configuration.subprocess_configs.map { |pool| required_connections(pool, fork_workers: false) }.max
      end

      threads = configuration.flattened_queue_string.split(";").sum do |group|
        group.split(":")[1].presence&.to_i || configuration.threads
      end
      # GoodJob needs connections for the shared executor and LISTEN/NOTIFY.
      threads + 3
    end

    def self.capacity_error(required)
      available = ActiveRecord::Base.connection_pool.size
      return if available.nil? || available >= required

      "GoodJob needs #{required} database connections per process for this configuration, but the pool has #{available}. " \
        "Increase the database pool or lower the thread counts."
    end
  end
end
