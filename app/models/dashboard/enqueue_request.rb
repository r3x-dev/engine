# frozen_string_literal: true

module Dashboard
  class EnqueueRequest < Run
    scope :for_workflow, ->(class_names) do
      where(job_class: R3x::Workflow::EnqueueJob.name).where(Arel.sql("serialized_params -> 'arguments' ->> 0").in(class_names))
    end

    def workflow_job_id
      workflow_arguments.third.fetch(:workflow_job_id)
    end

    def workflow_run
      Dashboard::Run.where(job_class: workflow_arguments.first, active_job_id: workflow_job_id).first
    end
  end
end
