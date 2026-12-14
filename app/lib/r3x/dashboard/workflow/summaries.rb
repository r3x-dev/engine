# frozen_string_literal: true

require "fugit"

module R3x
  module Dashboard
    module Workflow
      class Summaries
        DEFAULT_SORT = "health".freeze
        DEFAULT_DIRECTIONS = { "workflow" => "asc", "health" => "asc", "next_trigger" => "asc", "last_run" => "desc" }.freeze
        HEALTH_SORT_ORDER = ["failed", "finished", nil].freeze

        attr_reader :direction, :sort

        def self.default_direction_for(sort)
          DEFAULT_DIRECTIONS.fetch(normalize_sort(sort))
        end

        def self.normalize_direction(direction, sort:)
          normalized_direction = direction.to_s
          return default_direction_for(sort) unless %w[asc desc].include?(normalized_direction)

          normalized_direction
        end

        def self.normalize_sort(sort)
          normalized_sort = sort.to_s
          return DEFAULT_SORT unless DEFAULT_DIRECTIONS.key?(normalized_sort)

          normalized_sort
        end

        def initialize(sort: nil, direction: nil)
          @sort = self.class.normalize_sort(sort)
          @direction = self.class.normalize_direction(direction, sort: @sort)
        end

        def all
          workflows = catalog.all.map { |workflow| build_summary(workflow.fetch(:workflow_key)) }

          workflows.sort { |left, right| compare_workflows(left, right) }
        end

        def find!(workflow_key)
          catalog.find!(workflow_key)

          build_summary(workflow_key)
        end

        private

        def build_summary(workflow_key)
          recurring_tasks = catalog.recurring_tasks_for(workflow_key)
          runs = candidates_by_workflow.fetch(workflow_key.to_s, [])
          completed, unfinished = runs.partition(&:finished_at)
          last_run = runs.max_by { |run| [run.recorded_at, run.id] }
          outcome = completed.max_by { |run| [run.finished_at, run.id] }
          current_runs = unfinished.select { |run| run.current_rank == 1 }
          current = current_runs.first
          trigger_entries = recurring_tasks.sort_by(&:trigger_key).map { |task| build_trigger_entry(task) }
          class_name = recurring_tasks.first&.class_name || last_run&.class_name

          {
            class_name:,
            last_run: last_run && Workflow::LogicalRun.new(job: last_run, workflow_key:).summary,
            outcome: outcome_summary(outcome, workflow_key),
            current: current && Workflow::LogicalRun.new(job: current, workflow_key:).summary,
            unfinished_count: current_runs.sum(&:group_size),
            next_trigger_at: trigger_entries.filter_map { |entry| entry[:next_trigger_at] }.min,
            run_now_available: class_name.present? && !::Dashboard::Schedules.unavailable,
            title: workflow_key.titleize,
            trigger_count: trigger_entries.size,
            trigger_entries:,
            workflow_key:,
          }
        end

        def compare_workflows(left, right)
          comparison = case sort
          when "workflow"
            compare_text(left[:title], right[:title], direction:)
          when "health"
            compare_health(left, right)
          when "next_trigger"
            compare_time(left[:next_trigger_at], right[:next_trigger_at], direction:)
          when "last_run"
            compare_time(left.dig(:current, :recorded_at), right.dig(:current, :recorded_at), direction:)
          else
            raise ArgumentError, "Unsupported workflow sort: #{sort}"
          end

          return comparison unless comparison.zero?

          left[:workflow_key] <=> right[:workflow_key]
        end

        def compare_health(left, right)
          comparison = compare_numbers(
            health_rank(left.dig(:outcome, :status)),
            health_rank(right.dig(:outcome, :status)),
            direction:,
          )
          return comparison unless comparison.zero?

          comparison = compare_time(left.dig(:outcome, :recorded_at), right.dig(:outcome, :recorded_at), direction: "desc")
          return comparison unless comparison.zero?

          compare_text(left[:title], right[:title], direction: "asc")
        end

        def compare_numbers(left, right, direction:)
          comparison = left <=> right
          (direction == "desc") ? -comparison : comparison
        end

        def compare_text(left, right, direction:)
          comparison = left.to_s.downcase <=> right.to_s.downcase
          (direction == "desc") ? -comparison : comparison
        end

        def compare_time(left, right, direction:)
          return 0 if left.blank? && right.blank?
          return 1 if left.blank?
          return -1 if right.blank?

          comparison = left <=> right
          (direction == "desc") ? -comparison : comparison
        end

        def health_rank(status)
          HEALTH_SORT_ORDER.index(status) || HEALTH_SORT_ORDER.length
        end

        def build_trigger_entry(task)
          {
            cron: task.schedule,
            mode: "scheduled",
            next_trigger_at: next_trigger_at_for(task),
            queue_name: task.queue_name,
            unique_key: task.trigger_key,
          }
        end

        def next_trigger_at_for(recurring_task)
          parsed = Fugit.parse(recurring_task.schedule, multi: :fail)
          return unless parsed.is_a?(Fugit::Cron)

          parsed.next_time(Time.current).to_t
        rescue ArgumentError
          nil
        end

        def catalog
          @catalog ||= Workflow::Catalog.new
        end

        def candidates_by_workflow
          @candidates_by_workflow ||= ::Dashboard::Run.summary_candidates(class_names: catalog.class_names_to_keys.keys).group_by do |run|
            catalog.class_names_to_keys.fetch(run.class_name)
          end
        end

        def outcome_summary(run, workflow_key)
          @outcome_cutoff ||= ::Dashboard::Run.outcome_window.ago
          return unless run && run.finished_at > @outcome_cutoff

          Workflow::LogicalRun.new(job: run, workflow_key:).summary(include_error_details: true)
        end
      end
    end
  end
end
