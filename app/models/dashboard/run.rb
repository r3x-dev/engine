# frozen_string_literal: true

module Dashboard
  class Run < ApplicationRecord
    include R3x::Concerns::Logger

    STATUSES = %w[blocked failed finished queued running sleeping scheduled].freeze
    OUTCOME_STATUSES = %w[failed finished].freeze
    STATUS_PRIORITY = %w[running sleeping failed blocked queued scheduled finished].freeze
    LATEST_ACTIVITY_BUCKETS = [
      ["failed", :solid_queue_failed_executions, :created_at],
      ["finished", :solid_queue_jobs, :finished_at],
      ["running", :solid_queue_claimed_executions, :created_at],
      ["sleeping", :solid_queue_jobs, :created_at],
      ["blocked", :solid_queue_blocked_executions, :created_at],
      ["queued_ready", :solid_queue_ready_executions, :created_at],
      ["queued_waiting", :solid_queue_jobs, :created_at],
      ["scheduled", :solid_queue_scheduled_executions, :scheduled_at],
    ].freeze

    self.table_name = "solid_queue_jobs"

    serialize :arguments, coder: JSON

    has_one :recurring_execution, class_name: "SolidQueue::RecurringExecution", foreign_key: :job_id
    has_one :failed_execution, class_name: "SolidQueue::FailedExecution", foreign_key: :job_id
    has_one :scheduled_execution, class_name: "SolidQueue::ScheduledExecution", foreign_key: :job_id
    has_one :blocked_execution, class_name: "SolidQueue::BlockedExecution", foreign_key: :job_id
    has_one :ready_execution, class_name: "SolidQueue::ReadyExecution", foreign_key: :job_id
    has_one :claimed_execution, class_name: "SolidQueue::ClaimedExecution", foreign_key: :job_id

    scope :with_execution_associations, -> {
      includes(:failed_execution, :scheduled_execution, :blocked_execution, :ready_execution, :claimed_execution)
    }
    scope :dashboard_visible, ->(class_names) do
      visible_class_names = Array(class_names).compact_blank
      visible_class_names.present? ? where(class_name: visible_class_names) : none
    end
    scope :direct_workflows, -> { where("class_name LIKE ?", "Workflows::%") }
    scope :unfinished, -> { where(finished_at: nil).where.missing(:failed_execution) }
    scope :resumed, -> { where(resumptions_positive_sql) }
    # Keep this as a SQL subquery. Using `.ids` would materialize every resumed
    # job id in Ruby before applying the negation.
    scope :not_resumed, -> { where.not(id: unscoped.resumed.select(:id)) }
    scope :sleeping, -> {
      unfinished
        .left_joins(:claimed_execution, :blocked_execution)
        .where(
          "solid_queue_claimed_executions.job_id IS NULL AND " \
            "solid_queue_blocked_executions.job_id IS NULL",
        )
        .resumed
    }
    scope :for_status, ->(status) do
      case status.to_s
      when ""
        all
      when "blocked"
        unfinished.where.missing(:claimed_execution).joins(:blocked_execution)
      when "failed"
        joins(:failed_execution)
      when "finished"
        where.not(finished_at: nil).where.missing(:failed_execution)
      when "queued"
        unfinished.where.missing(:claimed_execution).where.missing(:blocked_execution).where.missing(:scheduled_execution).not_resumed
      when "running"
        unfinished.joins(:claimed_execution)
      when "scheduled"
        unfinished.where.missing(:claimed_execution).where.missing(:blocked_execution).joins(:scheduled_execution).not_resumed
      when "sleeping"
        sleeping
      else
        raise ArgumentError, "Unsupported status: #{status}"
      end
    end

    class EnqueueError < StandardError; end

    class << self
      def enqueue_direct!(class_name:, arguments:, queue_name:, priority:)
        Dashboard::DirectWorkflowEnqueuer.enqueue!(class_name:, arguments:, queue_name:, priority:)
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

      def recent_ids(limit:, class_names:, status: nil)
        status = status.presence&.to_s
        raise ArgumentError, "Unsupported status: #{status}" if status && !STATUSES.include?(status)

        visible_class_names = Array(class_names).compact_blank
        return [] if visible_class_names.empty?

        scope = with(dashboard_fragments: recent_fragments(class_names: visible_class_names), dashboard_runs: ranked_logical_runs)
          .from("dashboard_runs AS #{quoted_table_name}")
          .where(fragment_rank: 1)
        scope = scope.where(status_priority: STATUS_PRIORITY.index(status)) if status
        scope.order(recorded_at: :desc, id: :desc).limit(limit).pluck(:id)
      end

      def logical_count
        distinct.count(Arel.sql(logical_key_sql))
      end

      def resumptions_positive_sql
        arguments_column = "#{quoted_table_name}.#{connection.quote_column_name("arguments")}"

        case connection.adapter_name
        when /sqlite/i
          "COALESCE(json_extract(#{arguments_column}, '$.resumptions'), 0) > 0"
        when /postgres/i
          "COALESCE((#{arguments_column}::jsonb ->> 'resumptions')::integer, 0) > 0"
        else
          raise NotImplementedError, "Unsupported database adapter for dashboard run resumptions: #{connection.adapter_name}"
        end
      end

      def latest_activity_candidates(class_names:)
        ids = latest_activity_candidate_ids(class_names:)
        return [] if ids.empty?

        with_execution_associations.where(id: ids).to_a
      end

      def latest_outcome_candidates(class_names:)
        visible_class_names = Array(class_names).compact_blank
        return [] if visible_class_names.empty?

        ids = with(
          dashboard_fragments: recent_fragments(class_names: visible_class_names),
          dashboard_runs: ranked_logical_runs,
          dashboard_outcomes: ranked_outcome_fragments,
        ).from("dashboard_outcomes AS #{quoted_table_name}").where(outcome_rank: 1).pluck(:id)

        with_execution_associations.where(id: ids).to_a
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

      def logical_status(statuses, resumptions: 0)
        statuses = statuses + ["sleeping"] if sleeping?(statuses, resumptions:)
        STATUS_PRIORITY.find { |status| statuses.include?(status) } || "queued"
      end

      def sleeping?(statuses, resumptions: 0)
        return true if statuses.include?("sleeping")

        resumptions.positive? &&
          !statuses.include?("running") &&
          (statuses.include?("scheduled") || statuses.include?("queued"))
      end

      private

      def recent_fragments(class_names:)
        base_scope = dashboard_visible(class_names)

        LATEST_ACTIVITY_BUCKETS.map do |bucket, table_name, column_name|
          status = bucket.start_with?("queued") ? "queued" : bucket
          activity_status_scope(base_scope, bucket)
            .select(
              "#{quoted_table_name}.id, #{quoted_table_name}.class_name, #{quoted_table_name}.created_at",
              "#{logical_key_sql} AS logical_key",
              "#{recorded_at_sql(bucket, table_name, column_name)} AS recorded_at",
              "#{STATUS_PRIORITY.index(status)} AS status_priority",
              "#{%w[queued scheduled].include?(status) ? 1 : 0} AS waiting",
              "CASE WHEN #{resumptions_positive_sql} THEN 1 ELSE 0 END AS resumed",
            )
        end
      end

      def ranked_logical_runs
        selection = Arel.sql(<<~SQL.squish, running: STATUS_PRIORITY.index("running"), sleeping: STATUS_PRIORITY.index("sleeping"))
          id, logical_key, recorded_at,
          ROW_NUMBER() OVER (PARTITION BY logical_key ORDER BY created_at DESC, id DESC) AS fragment_rank,
          CASE
            WHEN MIN(status_priority) OVER (PARTITION BY logical_key) = :running
              THEN :running
            WHEN resumed = 1 AND MAX(waiting) OVER (PARTITION BY logical_key) = 1
              THEN :sleeping
            ELSE MIN(status_priority) OVER (PARTITION BY logical_key)
          END AS status_priority
        SQL

        from("dashboard_fragments").select(selection)
      end

      def ranked_outcome_fragments
        from("dashboard_runs AS #{quoted_table_name}")
          .joins(<<~SQL.squish)
            INNER JOIN dashboard_fragments outcome
              ON outcome.logical_key = #{quoted_table_name}.logical_key
              AND outcome.status_priority = #{quoted_table_name}.status_priority
          SQL
          .where(fragment_rank: 1, status_priority: OUTCOME_STATUSES.map { |status| STATUS_PRIORITY.index(status) })
          .select(Arel.sql(<<~SQL.squish))
            outcome.id,
            ROW_NUMBER() OVER (PARTITION BY outcome.class_name ORDER BY outcome.recorded_at DESC, outcome.id DESC) AS outcome_rank
          SQL
      end

      def logical_key_sql
        <<~SQL.squish
          CASE WHEN #{quoted_table_name}.active_job_id IS NULL OR TRIM(#{quoted_table_name}.active_job_id) = ''
            THEN 'job:' || #{quoted_table_name}.id
            ELSE 'aj:' || #{quoted_table_name}.active_job_id
          END
        SQL
      end

      def recorded_at_sql(bucket, table_name, column_name)
        case bucket
        when "sleeping"
          "COALESCE(solid_queue_ready_executions.created_at, " \
            "solid_queue_scheduled_executions.created_at, #{quoted_table_name}.updated_at)"
        when "scheduled"
          "COALESCE(solid_queue_scheduled_executions.scheduled_at, #{quoted_table_name}.scheduled_at, #{quoted_table_name}.created_at)"
        when "failed", "finished", "running", "blocked", "queued_ready", "queued_waiting"
          fallback = %w[failed finished running].include?(bucket) ? "updated_at" : "created_at"
          "COALESCE(#{connection.quote_table_name(table_name)}.#{connection.quote_column_name(column_name)}, " \
            "#{quoted_table_name}.#{fallback})"
        else
          raise ArgumentError, "Unsupported activity bucket: #{bucket}"
        end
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

      # Returns the latest activity run candidate IDs for the specified workflow class names.
      # To avoid N+1 database round-trips when fetching the latest run for each execution status,
      # we generate ranked subqueries for each status bucket and combine them using a UNION.
      def latest_activity_candidate_ids(class_names:)
        visible_class_names = Array(class_names).compact_blank
        return [] if visible_class_names.empty?

        base_scope = dashboard_visible(visible_class_names)

        sqls = LATEST_ACTIVITY_BUCKETS.map do |bucket, table_name, column_name|
          recorded_at = Arel.sql(recorded_at_sql(bucket, table_name, column_name))
          ranked_sql = activity_status_scope(base_scope, bucket)
            .select(run_table[:id].as("id"), latest_activity_rank(recorded_at).as("dashboard_rank"))
            .to_sql
          "SELECT id FROM (#{ranked_sql}) dashboard_latest_runs WHERE dashboard_rank = 1"
        end

        connection.select_values(sqls.join(" UNION "))
      end

      def activity_status_scope(base_scope, bucket)
        case bucket
        when "queued_ready"
          base_scope.for_status("queued").joins(:ready_execution)
        when "queued_waiting"
          base_scope.for_status("queued").where.missing(:ready_execution)
        when "sleeping"
          base_scope.for_status("sleeping").left_joins(:ready_execution, :scheduled_execution)
        else
          base_scope.for_status(bucket)
        end
      end

      def latest_activity_rank(recorded_at)
        window = Arel::Nodes::Window.new.partition(run_table[:class_name]).order(recorded_at.desc, run_table[:id].desc)

        Arel::Nodes::Over.new(Arel::Nodes::NamedFunction.new("ROW_NUMBER", []), window)
      end

      def run_table
        arel_table
      end
    end

    def resumptions
      return 0 unless serialized_active_job_payload?

      fetch_key(normalized_arguments, "resumptions").to_i
    end

    def observed_resumptions
      resumptions + (resumed_execution_started? ? 1 : 0)
    end

    def status
      return "failed" if failed_execution.present?
      return "finished" if finished_at.present?
      return "running" if claimed_execution.present?
      return "blocked" if blocked_execution.present?
      return "sleeping" if resumptions.positive?
      return "scheduled" if scheduled_execution.present?
      return "queued" if ready_execution.present?

      "queued"
    end

    def recorded_at
      case status
      when "failed"
        failed_execution&.created_at || updated_at
      when "running"
        claimed_execution&.created_at || updated_at
      when "sleeping"
        ready_execution&.created_at || scheduled_execution&.created_at || updated_at
      when "queued"
        ready_execution&.created_at || created_at
      when "blocked"
        blocked_execution&.created_at || created_at
      when "scheduled"
        scheduled_execution&.scheduled_at || scheduled_at || created_at
      else
        finished_at || updated_at
      end
    end

    def workflow_arguments
      @workflow_arguments ||= if serialized_active_job_payload?
        Array(fetch_key(normalized_arguments, "arguments"))
      else
        Array(normalized_arguments)
      end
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

    def normalized_arguments
      @normalized_arguments ||= self.class.normalize_arguments(arguments)
    end

    def serialized_active_job_payload?
      normalized_arguments.is_a?(Hash) &&
        fetch_key(normalized_arguments, "job_class").present? &&
        normalized_arguments.key?("arguments")
    end

    def resumed_execution_started?
      continuation_started? && (finished_at.present? || failed_execution.present? || claimed_execution.present?)
    end

    def continuation_started?
      continuation = fetch_key(normalized_arguments, "continuation")
      return false unless continuation.is_a?(Hash)

      Array(fetch_key(continuation, "completed")).any? || fetch_key(continuation, "current").present?
    end

    def fetch_key(hash, key)
      hash[key] || hash[key.to_sym]
    end
  end
end
