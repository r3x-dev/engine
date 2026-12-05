# frozen_string_literal: true

module R3x
  module Workflow
    # Receipts and queue inserts must use the same database transaction. Receipts
    # deliberately outlive queue history and are not subject to queue cleanup.
    class Admission < SolidQueue::Record
      self.table_name = "r3x_workflow_admissions"

      def self.admit!(workflow_job_id)
        completed = transaction(requires_new: true) do
          # rubocop:disable Rails/SkipsModelValidations -- The unique index arbitrates concurrent admission.
          next true unless insert({ workflow_job_id: }, unique_by: :workflow_job_id, returning: [:workflow_job_id]).any?
          # rubocop:enable Rails/SkipsModelValidations

          yield
          true
        end

        raise "Workflow admission was rolled back" unless completed
      end
    end
  end
end
