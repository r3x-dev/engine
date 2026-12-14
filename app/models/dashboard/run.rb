# frozen_string_literal: true

module Dashboard
  class Run < ApplicationRecord
    STATUSES = %w[blocked failed finished queued running sleeping scheduled].freeze

    self.table_name = "good_jobs"

    alias_attribute :class_name, :job_class

    has_one :waiting_claim, -> { waiting }, class_name: "GoodJob::ConcurrencyClaim", foreign_key: :job_id
    attribute :first_attempt_at, :datetime
    attribute :first_attempt_params, :jsonb
    attribute :failure_backtrace, :string, array: true

    has_many :executions, class_name: "GoodJob::Execution", foreign_key: :active_job_id

    scope :dashboard_visible, ->(class_names) { where(job_class: Array(class_names).compact_blank) }
    scope :direct_workflows, -> { where("job_class LIKE ?", "Workflows::%") }
    scope :with_first_attempt, -> do
      first_attempt = GoodJob::Execution.where("good_job_executions.active_job_id = good_jobs.id").order(:created_at, :id).limit(1)
      select(
        "good_jobs.*",
        "(#{first_attempt.select(:created_at).to_sql}) AS first_attempt_at",
        "(#{first_attempt.select(:serialized_params).to_sql}) AS first_attempt_params",
      )
    end

    class << self
      def enqueue_direct!(...)
        Dashboard::DirectWorkflowEnqueuer.enqueue!(...)
      end

      def trigger_enqueue_options_for(task)
        return if task.blank? || task.direct_workflow_class_name.blank?

        {
          class_name: task.direct_workflow_class_name,
          arguments: task.arguments,
          queue_name: task.queue_name,
          priority: task.priority,
        }
      end

      def manual_enqueue_options_for(workflow_key:, class_name: nil, recurring_task: nil, last_run: nil)
        resolved_class_name = class_name.presence ||
          recurring_task&.direct_workflow_class_name ||
          last_run&.class_name ||
          default_workflow_class_name(workflow_key)

        return if resolved_class_name.blank?

        {
          class_name: resolved_class_name,
          arguments: [],
          queue_name: recurring_task&.queue_name || last_run&.queue_name,
          priority: recurring_task&.priority || last_run&.priority,
        }
      end

      def for_status(status)
        status = status.to_s
        return all if status.blank?

        raise ArgumentError, "Unsupported status: #{status}" unless STATUSES.include?(status)

        where(Arel.sql(status_sql).eq(status))
      end

      def recent(limit:, class_names:, status: nil)
        visible_class_names = Array(class_names).compact_blank
        return none if visible_class_names.empty?

        dashboard_visible(visible_class_names).for_status(status)
          .order(Arel.sql("#{recorded_at_sql} DESC"), id: :desc).limit(limit)
      end

      def summary_candidates(class_names:)
        # GoodJob keeps all attempts for an Active Job ID on one job row.
        visible = dashboard_visible(class_names)
        outcomes = visible.where.not(finished_at: nil)
          .select("DISTINCT ON (job_class) good_jobs.*")
          .order(:job_class, finished_at: :desc, id: :desc)

        # Now and the latest recorded activity can point to different unfinished runs.
        group = "PARTITION BY job_class, finished_at IS NULL"
        activity = "#{recorded_at_sql} DESC, id DESC"
        current = "#{running_sql} DESC, #{ready_at_sql} ASC NULLS LAST, #{activity}"
        eligible = with(candidates: [outcomes, visible.where(finished_at: nil)]).from("candidates AS good_jobs")
        ranked = eligible.select(
          "good_jobs.*",
          "ROW_NUMBER() OVER (#{group} ORDER BY #{activity}) AS activity_rank",
          "ROW_NUMBER() OVER (#{group} ORDER BY #{current}) AS current_rank",
          "COUNT(*) OVER (#{group}) AS group_size",
        )

        from(ranked, :good_jobs)
          .select("good_jobs.*", failure_backtrace_sql)
          .where("activity_rank = 1 OR current_rank = 1")
          .order(Arel.sql(current))
          .includes(:waiting_claim)
      end

      def outcome_window
        GoodJob.configuration.cleanup_preserved_jobs_before_seconds_ago.seconds
      end

      def active_during(time_range)
        attempts = GoodJob::Execution.where(created_at: time_range).or(GoodJob::Execution.where(finished_at: time_range))
        wakeups = for_status("sleeping").where(scheduled_at: time_range)
        where(Arel.sql(recorded_at_sql).between(time_range)).or(wakeups).or(where(id: attempts.select(:active_job_id)))
      end

      def normalize_arguments(argument)
        case argument
        when Array
          argument.map { |item| normalize_arguments(item) }
        when Hash
          normalize_hash(argument)
        else
          argument
        end
      end

      def default_workflow_class_name(workflow_key)
        "Workflows::#{workflow_key.to_s.camelize}"
      end

      private

      def running_sql
        # GoodJob keeps performed_at when it releases an interrupted worker's lock.
        "(good_jobs.performed_at IS NOT NULL AND good_jobs.locked_by_id IS NOT NULL)"
      end

      def status_sql
        <<~SQL.squish
          CASE
            WHEN good_jobs.finished_at IS NOT NULL AND good_jobs.error IS NOT NULL THEN 'failed'
            WHEN good_jobs.finished_at IS NOT NULL THEN 'finished'
            WHEN #{running_sql} THEN 'running'
            WHEN #{waiting_claim_sql} THEN 'blocked'
            WHEN #{continuation_pending_sql} THEN 'sleeping'
            WHEN good_jobs.scheduled_at > #{connection.quote(Time.current)} THEN 'scheduled'
            ELSE 'queued'
          END
        SQL
      end

      def ready_at_sql
        # Due jobs share the same ready time. Blocked jobs have no known start time.
        <<~SQL.squish
          CASE WHEN finished_at IS NULL AND NOT #{running_sql} AND NOT #{waiting_claim_sql}
            THEN GREATEST(scheduled_at, #{connection.quote(Time.current)})
          END
        SQL
      end

      def recorded_at_sql
        <<~SQL.squish
          CASE
            WHEN good_jobs.finished_at IS NOT NULL THEN good_jobs.finished_at
            WHEN good_jobs.performed_at IS NOT NULL THEN good_jobs.performed_at
            WHEN #{waiting_claim_sql} THEN good_jobs.updated_at
            WHEN #{continuation_pending_sql} THEN good_jobs.updated_at
            ELSE GREATEST(good_jobs.scheduled_at, good_jobs.created_at)
          END
        SQL
      end

      def continuation_pending_sql
        # Active Job saves a checkpoint before it increments the resumption count.
        <<~SQL.squish
          COALESCE((good_jobs.serialized_params ->> 'resumptions')::integer, 0) > 0
            OR COALESCE(jsonb_array_length(good_jobs.serialized_params -> 'continuation' -> 'completed'), 0) > 0
            OR good_jobs.serialized_params -> 'continuation' ->> 'current' IS NOT NULL
        SQL
      end

      def waiting_claim_sql
        waiting_claims = GoodJob::ConcurrencyClaim.waiting.where("good_job_concurrency_claims.job_id = good_jobs.id")
        "EXISTS (#{waiting_claims.select(1).to_sql})"
      end

      def failure_backtrace_sql
        <<~SQL.squish
          CASE WHEN good_jobs.finished_at IS NOT NULL AND good_jobs.error IS NOT NULL THEN
            COALESCE((
              SELECT error_backtrace FROM good_job_executions
              WHERE active_job_id = good_jobs.id
              ORDER BY created_at DESC, id DESC
              LIMIT 1
            ), '{}')
          END AS failure_backtrace
        SQL
      end

      def normalize_hash(argument)
        normalized = argument.each_with_object({}) do |(key, value), hash|
          hash[key] = normalize_arguments(value)
        end
        symbolize_marked_keys!(normalized, "_aj_ruby2_keywords")
        symbolize_marked_keys!(normalized, "_aj_symbol_keys")
        normalized
      end

      def symbolize_marked_keys!(hash, marker)
        Array(hash.delete(marker)).each do |key|
          next unless hash.key?(key)

          hash[key.to_sym] = hash.delete(key)
        end
      end
    end

    def resumptions
      serialized_params.fetch("resumptions", 0).to_i
    end

    def observed_resumptions
      resumptions + (continued_execution_started? ? 1 : 0)
    end

    def status
      return error.nil? ? "finished" : "failed" if finished_at
      return "running" if performed_at && locked_by_id
      return "blocked" if waiting_claim
      return "sleeping" if continuation_pending?
      return "scheduled" if scheduled_at && scheduled_at > Time.current

      "queued"
    end

    def recorded_at
      return finished_at if finished_at
      return performed_at if performed_at
      return updated_at if waiting_claim || continuation_pending?

      [scheduled_at, created_at].compact.max
    end

    def started_at
      first_attempt_at || performed_at || created_at
    end

    def failure
      error if status == "failed"
    end

    def failure_details
      return unless failure

      parts = error.match(/\A([\w:]+): (.*)\z/m)
      return error unless parts

      error_class, message = parts.captures
      backtrace = failure_backtrace || executions.order(created_at: :desc, id: :desc).pick(:error_backtrace)
      { error_class:, message:, backtrace: }
    end

    def initial_serialized_params
      first_attempt_params || serialized_params
    end

    def workflow_arguments
      @workflow_arguments ||= self.class.normalize_arguments(initial_serialized_params.fetch("arguments"))
    end

    def trigger_key
      candidate = workflow_arguments.first
      return candidate if candidate.is_a?(String) && candidate.present?

      nil
    end

    def trigger_payload
      options = workflow_arguments.second
      return unless options.is_a?(Hash)

      options["trigger_payload"] || options[:trigger_payload]
    end

    private

    def continuation_pending?
      resumptions.positive? || continuation_started?
    end

    def continued_execution_started?
      (finished_at || performed_at) && continuation_started?
    end

    def continuation_started?
      continuation = serialized_params["continuation"]
      return false unless continuation.is_a?(Hash)

      Array(continuation["completed"]).any? || continuation["current"].present?
    end
  end
end
