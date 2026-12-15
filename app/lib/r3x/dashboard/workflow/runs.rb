# frozen_string_literal: true

module R3x
  module Dashboard
    module Workflow
      class Runs
        DEFAULT_LIMIT = 50
        ACTIVITY_WINDOW = 24.hours

        def self.statuses
          ::Dashboard::Run::STATUSES
        end

        def initialize(workflow_key: nil, status: nil, limit: DEFAULT_LIMIT)
          @workflow_key = workflow_key.presence
          @status = status.presence&.to_s
          @limit = limit.to_i.positive? ? limit.to_i : DEFAULT_LIMIT
        end

        def all
          logical_runs(recent_jobs(limit))
        end

        def page(number, recent_activity: false)
          jobs = recent_jobs(limit + 1).offset((number - 1) * limit)
          if recent_activity
            now = Time.current
            jobs = jobs.active_during(ACTIVITY_WINDOW.ago(now)..now)
          end

          jobs = jobs.to_a
          { runs: logical_runs(jobs.first(limit)), older: jobs.size > limit }
        end

        def find!(job_id, with_schedule: false)
          find_logical_run!(job_id, with_schedule:).to_h(include_error_details: true)
        end

        def find_for_rerun!(job_id)
          find_logical_run!(job_id).rerun_options
        end

        private

        attr_reader :limit, :status, :workflow_key

        def recent_jobs(row_limit)
          ::Dashboard::Run.recent(limit: row_limit, class_names: relevant_class_names, status:)
            .with_first_attempt.includes(:waiting_claim)
        end

        def logical_runs(jobs)
          jobs.map { |job| Workflow::LogicalRun.new(job:, workflow_key: catalog.class_names_to_keys.fetch(job.class_name)).to_h }
        end

        def find_logical_run!(job_id, with_schedule: false)
          job = ::Dashboard::Run.with_first_attempt.find(job_id)
          key = ::Dashboard::Run.key_from_class_name(job.class_name)
          raise KeyError, "Unknown workflow run '#{job_id}'" if key.blank?

          task = ::Dashboard::Schedules.all.find { |entry| entry.class_name == job.class_name } if with_schedule
          Workflow::LogicalRun.new(job:, workflow_key: task&.workflow_key || key)
        rescue ActiveRecord::RecordNotFound
          raise KeyError, "Unknown workflow run '#{job_id}'"
        end

        def catalog
          @catalog ||= Workflow::Catalog.new
        end

        def relevant_class_names
          workflow_key.present? ? catalog.class_names_for(workflow_key) : catalog.class_names_to_keys.keys
        end
      end
    end
  end
end
