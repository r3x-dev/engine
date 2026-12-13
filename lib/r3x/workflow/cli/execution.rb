# frozen_string_literal: true

module R3x
  module Workflow
    class Cli
      module Execution
        attr_accessor :queue_adapter

        def retry_job(...)
          super || raise(enqueue_error || ActiveJob::EnqueueError.new("Workflow retry enqueue was aborted for #{self.class.name}"))
        end

        private

        # GoodJob checks the class adapter. Only this instance resumes in the CLI.
        def _good_job_concurrency_before_enqueue
        end
      end
    end
  end
end
