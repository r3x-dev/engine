# frozen_string_literal: true

module DashboardJobRows
  extend self

  def serialized_job_payload(job_class_name:, arguments:, queue_name: "default", priority: nil)
    build_active_job(
      job_class_name:,
      arguments:,
      queue_name:,
      priority:,
    ).serialize
  end

  def create_job!(job_class_name:, arguments:, queue_name: "default", priority: nil, active_job_id: nil, **attributes)
    payload = serialized_job_payload(job_class_name:, arguments:, queue_name:, priority:)
    job_id = active_job_id || payload.fetch("job_id")
    payload["job_id"] = job_id

    GoodJob::Job.create!(
      {
        id: job_id,
        active_job_id: job_id,
        queue_name:,
        job_class: job_class_name,
        priority: priority || 0,
        serialized_params: payload,
      }.merge(attributes),
    )
  end

  def running_at(time)
    { performed_at: time, locked_at: time, locked_by_id: SecureRandom.uuid }
  end

  def fail_job!(job_id:, error:, created_at: Time.current)
    error = error.to_json if error.is_a?(Hash)
    GoodJob::Job.find(job_id).update!(error:, finished_at: created_at)
  end

  def block_job!(job_id:, created_at: Time.current)
    GoodJob::ConcurrencyClaim.create!(job_id:, key: "test-key", state: GoodJob::ConcurrencyClaim::WAITING, created_at:)
  end

  private

  def build_active_job(job_class_name:, arguments:, queue_name:, priority:)
    job_class = Class.new(ActiveJob::Base) do
      self.queue_name = queue_name
      self.priority = priority unless priority.nil?

      define_singleton_method(:name) { job_class_name }

      def perform(*)
      end
    end

    positional_arguments = Array(arguments).dup
    keyword_arguments = positional_arguments.last.is_a?(Hash) ? positional_arguments.pop.transform_keys(&:to_sym) : {}

    if keyword_arguments.empty?
      job_class.new(*positional_arguments)
    else
      job_class.new(*positional_arguments, **keyword_arguments)
    end
  end
end
