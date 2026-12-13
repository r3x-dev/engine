# frozen_string_literal: true

module R3x
  module Dashboard
    module Workflow
      class Runs
        DEFAULT_LIMIT = 50

        def self.statuses
          ::Dashboard::Run::STATUSES
        end

        def initialize(workflow_key: nil, status: nil, limit: DEFAULT_LIMIT)
          @workflow_key = workflow_key.presence
          @status = status.presence&.to_s
          @limit = limit.to_i.positive? ? limit.to_i : DEFAULT_LIMIT
        end

        def all
          ::Dashboard::Run.recent(limit:, class_names: relevant_class_names, status:)
            .with_first_attempt.includes(:waiting_claim)
            .filter_map { |job| build_logical_run(job)&.to_h }
        end

        def find!(job_id)
          find_logical_run!(job_id).to_h(include_error_details: true)
        end

        def find_for_rerun!(job_id)
          find_logical_run!(job_id).rerun_options
        end

        private

        attr_reader :limit, :status, :workflow_key

        def find_logical_run!(job_id)
          job = ::Dashboard::Run.with_first_attempt.find(job_id)
          build_logical_run(job) || raise(KeyError, "Unknown workflow run '#{job_id}'")
        rescue ActiveRecord::RecordNotFound
          raise KeyError, "Unknown workflow run '#{job_id}'"
        end

        def build_logical_run(job)
          key = catalog.workflow_key_for(job.class_name)
          Workflow::LogicalRun.new(job:, workflow_key: key) if key.present?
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
