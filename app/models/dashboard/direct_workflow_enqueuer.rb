# frozen_string_literal: true

module Dashboard
  class DirectWorkflowEnqueuer
    include R3x::Concerns::Logger

    def self.enqueue!(...)
      new(...).enqueue!
    end

    def initialize(class_name:, queue_name:, priority:, arguments: [], serialized_arguments: nil)
      @arguments = arguments
      @serialized_arguments = serialized_arguments
      @class_name = class_name.to_s
      @priority = priority
      @queue_name = queue_name
    end

    def enqueue!
      job = request_job
      # GoodJob sends NOTIFY after the insert. Commit both before acknowledging the request.
      request_id = GoodJob::Job.transaction(requires_new: true) do
        raise ActiveRecord::Rollback unless job.enqueue && job.provider_job_id

        job.provider_job_id
      end
      return request_id if request_id

      raise(job.enqueue_error || ActiveJob::EnqueueError.new("Run request enqueue was aborted"))
    rescue ActiveJob::EnqueueError, ActiveJob::SerializationError, ActiveRecord::ActiveRecordError => e
      logger.error(
        "Dashboard direct enqueue failed class_name=#{class_name} " \
        "queue=#{queue_name.presence || 'default'} priority=#{priority.inspect} " \
        "error_class=#{e.class} error_message=#{e.message}",
      )

      raise Dashboard::Run::EnqueueError, "Direct workflow enqueue failed"
    end

    private

    attr_reader :arguments, :class_name, :priority, :queue_name, :serialized_arguments

    # Deliberately bypasses constantizing workflow classes. Web pods can enqueue
    # workflow runs from persisted runtime data without loading workflow packs;
    # jobs pods resolve and execute the real class when GoodJob performs it.
    def request_job
      job = R3x::Workflow::EnqueueJob.new(
        class_name, arguments,
        workflow_job_id: SecureRandom.uuid, queue_name:, priority:
      )
      if serialized_arguments
        # Rerun keeps the original Active Job payload until the worker has loaded the pack.
        serialized = ActiveJob::Arguments.serialize(job.arguments)
        serialized[1] = serialized_arguments
        job.serialized_arguments = serialized
      end
      job.queue_name = queue_name if queue_name.present?
      job.priority = priority unless priority.nil?
      job
    end
  end
end
