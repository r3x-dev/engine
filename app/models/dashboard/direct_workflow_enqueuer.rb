# frozen_string_literal: true

module Dashboard
  class DirectWorkflowEnqueuer
    include R3x::Concerns::Logger

    def self.enqueue!(...)
      new(...).enqueue!
    end

    def initialize(class_name:, arguments:, queue_name:, priority:)
      @arguments = arguments
      @class_name = class_name.to_s
      @priority = priority
      @queue_name = queue_name
    end

    def enqueue!
      job = request_job
      job.enqueue
      return job.provider_job_id if job.successfully_enqueued? && job.provider_job_id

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

    attr_reader :arguments, :class_name, :priority, :queue_name

    # Deliberately bypasses constantizing workflow classes. Web pods can enqueue
    # workflow runs from persisted runtime data without loading workflow packs;
    # jobs pods resolve and execute the real class when GoodJob performs it.
    def request_job
      job = R3x::Workflow::EnqueueJob.new(
        class_name, Dashboard::Run.normalize_arguments(arguments),
        workflow_job_id: SecureRandom.uuid, queue_name:, priority:
      )
      job.queue_name = queue_name if queue_name.present?
      job.priority = priority unless priority.nil?
      job
    end
  end
end
