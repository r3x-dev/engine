# frozen_string_literal: true

module Dashboard
  class EnqueueRequest < Run
    scope :admissions, -> { where(job_class: R3x::Workflow::EnqueueJob.name) }
    scope :for_workflow, ->(class_names) do
      admissions.where(Arel.sql("serialized_params -> 'arguments' ->> 0").in(class_names))
    end

    def workflow_class_name
      serialized_arguments.fetch(0)
    end

    def workflow_key
      self.class.key_from_class_name(workflow_class_name)
    end

    def workflow_job_id
      serialized_arguments.fetch(2).fetch("workflow_job_id")
    end

    def workflow_run
      Dashboard::Run.where(job_class: workflow_class_name, active_job_id: workflow_job_id).first
    end
  end
end
