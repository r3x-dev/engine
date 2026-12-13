# frozen_string_literal: true

module R3x
  module GoodJobSchema
    extend self

    def verify_cron!
      GoodJob::Job.with_connection do |connection|
        verify_tables!(connection)
        # The notifier recovers inactive processes even without advisory heartbeat.
        verify_privileges!(connection, %w[good_jobs], %w[UPDATE])
        verify_privileges!(connection, %w[good_job_concurrency_claims], %w[SELECT UPDATE DELETE])
        process_grants = GoodJob.configuration.advisory_lock_heartbeat ? %w[SELECT INSERT UPDATE DELETE] : %w[SELECT DELETE]
        verify_privileges!(connection, %w[good_job_processes], process_grants)

        # Check write access and PostgreSQL's unique occurrence index without creating a job.
        connection.execute(<<~SQL)
          INSERT INTO good_jobs SELECT * FROM good_jobs WHERE FALSE
          ON CONFLICT (cron_key, cron_at) WHERE cron_key IS NOT NULL DO NOTHING
          RETURNING id, active_job_id, job_class, queue_name, priority, serialized_params,
                    scheduled_at, created_at, updated_at, labels, concurrency_key
        SQL
      end
    end

    def verify_worker!
      GoodJob::Job.with_connection do |connection|
        verify_tables!(connection)
        verify_privileges!(connection, %w[good_job_processes good_job_concurrency_claims])
        verify_privileges!(connection, %w[good_jobs good_job_executions], %w[SELECT INSERT UPDATE])
        if GoodJob.configuration.cleanup_interval_jobs || GoodJob.configuration.cleanup_interval_seconds
          verify_privileges!(connection, %w[good_jobs good_job_executions good_job_batches], %w[SELECT DELETE])
        end

        # Grants alone do not rule out a read-only connection.
        connection.execute(<<~SQL)
          UPDATE good_jobs SET performed_at = NULL WHERE FALSE
          RETURNING id, active_job_id, scheduled_at, finished_at, locked_by_id, locked_at, lock_type
        SQL
      end
    end

    private

    def verify_tables!(connection)
      # Require the worker tables without reading job payloads or execution history.
      connection.execute(<<~SQL)
        SELECT key, value, 'good_job_executions'::regclass, 'good_job_batches'::regclass
        FROM good_job_settings LIMIT 0
      SQL
      connection.execute("SELECT id, state, lock_type, updated_at FROM good_job_processes LIMIT 0")
    end

    def verify_privileges!(connection, tables, privileges = %w[SELECT INSERT UPDATE DELETE])
      sql = <<~SQL
        SELECT privilege || ' on ' || relation
        FROM unnest(ARRAY[?]) AS relation CROSS JOIN unnest(ARRAY[?]) AS privilege
        WHERE NOT has_table_privilege(relation, privilege)
      SQL
      missing = connection.select_values(GoodJob::Job.sanitize_sql_array([sql, tables, privileges]))
      raise "GoodJob requires #{missing.join(', ')}" if missing.any?
    end
  end
end
