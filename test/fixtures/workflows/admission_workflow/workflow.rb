# frozen_string_literal: true

module Workflows
  class AdmissionWorkflow < R3x::Workflow::Base
    include GoodJob::ActiveJobExtensions::Concurrency

    good_job_concurrency_rule(
      label: -> {
        options = arguments.last
        partition = options.dig(:trigger_payload, "partition") if options.is_a?(Hash)
        "admission/#{self.class.name}/#{partition || "all"}"
      },
      apply_label: true,
      perform_limit: 1,
    )

    self.resume_options = { wait: 1.minute }

    trigger :schedule, key: :scheduled, cron: "0 * * * *"
    trigger :manual, key: :manual

    before_enqueue { throw :abort if callback_scenario == "abort" }

    around_enqueue if: -> { callback_scenario == "rollback_enqueued_child" } do |_job, enqueue|
      GoodJob::Job.transaction(requires_new: true) do
        enqueue.call
        raise ActiveRecord::Rollback
      end
    end

    after_enqueue do
      raise "Admission callback failed" if callback_scenario == "raise_after_enqueue"
      if callback_scenario == "rollback_before_commit"
        GoodJob::Job.connection.current_transaction.before_commit { raise ActiveRecord::Rollback }
      end
    end

    def run
      step :prepare do
        nil
      end

      step :deliver, isolated: true do
        nil
      end
    end

    private

    def callback_scenario
      options = arguments.last
      options.dig(:trigger_payload, "callback") if options.is_a?(Hash)
    end
  end
end
