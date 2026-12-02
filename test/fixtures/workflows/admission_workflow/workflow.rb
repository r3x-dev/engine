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

    before_enqueue { throw :abort if arguments.first == "abort" }

    def run
      step :prepare do
        nil
      end

      step :deliver, isolated: true do
        nil
      end
    end
  end
end
