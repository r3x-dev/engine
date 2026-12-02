# frozen_string_literal: true

module Dashboard
  class EnqueueRequest < Run
    scope :for_workflow, ->(class_names) do
      where(class_name: R3x::Workflow::EnqueueJob.name).where(Arel.sql("arguments::jsonb -> 'arguments' ->> 0").in(class_names))
    end

    def workflow_job_id
      workflow_arguments.third.fetch(:workflow_job_id)
    end

    def workflow_run
      Dashboard::Run.where(class_name: workflow_arguments.first, active_job_id: workflow_job_id).order(:id).first
    end
  end
end
