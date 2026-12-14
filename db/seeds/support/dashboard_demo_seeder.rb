# frozen_string_literal: true

module Seeds
  class DashboardDemoSeeder
    DEMO_CLASS_PREFIX = "Demo::Dashboard::".freeze

    def seed!
      clear_demo_data!

      demo_definitions.map do |definition|
        create_recurring_task!(definition)
        create_run!(definition)
      end
    end

    def print_summary(runs)
      puts "Seeded dashboard demo data for local UI review:"
      puts "  /"
      puts "  /workflow-runs"

      runs.each { |run| puts "  /workflow-runs/#{run.fetch(:job_id)}  #{run.fetch(:status)}  #{run.fetch(:workflow_key).titleize}" }
    end

    private

    def demo_definitions
      now = Time.current

      [
        {
          workflow_key: "demo_monitoring",
          class_name: "#{DEMO_CLASS_PREFIX}MonitoringJob",
          queue_name: "default",
          priority: 0,
          schedule: "15 * * * *",
          trigger_key: "schedule:hourly",
          status: "finished",
          created_at: now - 18.hours,
          updated_at: now - 17.hours,
          finished_at: now - 17.hours,
        },
        {
          workflow_key: "demo_feed_watch",
          class_name: "#{DEMO_CLASS_PREFIX}FeedWatchJob",
          queue_name: "feeds",
          priority: 10,
          schedule: "*/10 * * * *",
          trigger_key: "schedule:external",
          status: "failed",
          created_at: now - 3.hours,
          updated_at: now - 2.hours - 52.minutes,
          failed_at: now - 2.hours - 52.minutes,
          error: <<~ERROR.strip,
            HTTPX::TimeoutError: execution expired while polling external feed
            app/lib/r3x/client/http.rb:41:in `get'
            workflows/external/feed_watch/workflow.rb:18:in `run'
          ERROR
        },
        {
          workflow_key: "demo_invoice_dispatch",
          class_name: "#{DEMO_CLASS_PREFIX}InvoiceDispatchJob",
          queue_name: "mailers",
          priority: 5,
          schedule: "0 */6 * * *",
          trigger_key: "schedule:dispatch",
          status: "running",
          created_at: now - 12.minutes,
          updated_at: now - 11.minutes,
          claimed_at: now - 11.minutes,
        },
        {
          workflow_key: "demo_inventory_sync",
          class_name: "#{DEMO_CLASS_PREFIX}InventorySyncJob",
          queue_name: "low",
          priority: 20,
          schedule: "*/5 * * * *",
          trigger_key: "schedule:inventory",
          status: "finished",
          created_at: now - 24.minutes,
          updated_at: now - 23.minutes,
          finished_at: now - 23.minutes,
        },
        {
          workflow_key: "demo_retention_cleanup",
          class_name: "#{DEMO_CLASS_PREFIX}RetentionCleanupJob",
          queue_name: "maintenance",
          priority: 30,
          schedule: "30 2 * * *",
          trigger_key: "schedule:nightly",
          status: "scheduled",
          created_at: now - 5.minutes,
          updated_at: now - 5.minutes,
          scheduled_at: now + 35.minutes,
        },
        {
          workflow_key: "demo_workshop_monitoring",
          class_name: "#{DEMO_CLASS_PREFIX}WorkshopMonitoringJob",
          queue_name: "default",
          priority: 0,
          schedule: "0 12 * * *",
          trigger_key: "schedule:workshop",
          status: "sleeping",
          created_at: now - 4.minutes,
          updated_at: now - 3.minutes,
          scheduled_at: now + 2.days,
          resumptions: 1,
          continuation: { "completed" => %w[check_camera_1 check_camera_2] },
        },
      ]
    end

    def clear_demo_data!
      GoodJob::Job.where("job_class LIKE ?", "#{DEMO_CLASS_PREFIX}%").destroy_all
      Dashboard::RecurringTask.where(key: demo_definitions.map { |definition| recurring_task_key(definition) }).delete_all
    end

    def create_recurring_task!(definition)
      ensure_demo_job_class!(definition.fetch(:class_name))

      Dashboard::RecurringTask.create!(
        key: recurring_task_key(definition),
        schedule: definition.fetch(:schedule),
        class_name: definition.fetch(:class_name),
        arguments: [definition.fetch(:trigger_key)],
        queue_name: definition.fetch(:queue_name),
      )
    end

    def ensure_demo_job_class!(class_name)
      class_name.constantize
    rescue NameError
      namespace_name, _, constant_name = class_name.rpartition("::")
      namespace = namespace_name.split("::").reduce(Object) do |parent, name|
        parent.const_defined?(name, false) ? parent.const_get(name, false) : parent.const_set(name, Module.new)
      end

      namespace.const_set(constant_name, Class.new(ActiveJob::Base) do
        def perform(*)
        end
      end)
    end

    def create_run!(definition)
      payload = serialized_job_payload(
        job_class_name: definition.fetch(:class_name),
        arguments: [definition.fetch(:trigger_key)],
        queue_name: definition.fetch(:queue_name),
        priority: definition.fetch(:priority),
        continuation: definition[:continuation],
        resumptions: definition[:resumptions].to_i,
      )
      job_id = payload.fetch("job_id")
      GoodJob::Job.create!(
        id: job_id,
        active_job_id: job_id,
        job_class: definition.fetch(:class_name),
        queue_name: definition.fetch(:queue_name),
        priority: definition.fetch(:priority),
        serialized_params: payload,
        created_at: definition.fetch(:created_at),
        updated_at: definition.fetch(:updated_at),
        scheduled_at: definition[:scheduled_at] || (2.days.from_now if definition[:claimed_at]),
        performed_at: definition[:claimed_at],
        locked_at: definition[:claimed_at],
        locked_by_id: (SecureRandom.uuid if definition[:claimed_at]),
        finished_at: definition[:finished_at] || definition[:failed_at],
        error: definition[:error],
      )

      definition.merge(job_id:)
    end

    def recurring_task_key(definition)
      "workflow:#{definition.fetch(:workflow_key)}:#{definition.fetch(:trigger_key)}"
    end

    def serialized_job_payload(job_class_name:, arguments:, queue_name:, priority:, continuation: nil, resumptions: 0)
      payload = Class.new(ActiveJob::Base) do
        self.queue_name = queue_name
        self.priority = priority unless priority.nil?

        define_singleton_method(:name) { job_class_name }

        def perform(*)
        end
      end.new(*arguments).serialize

      payload["continuation"] = continuation if continuation.present?
      payload["resumptions"] = resumptions if resumptions.positive?
      payload
    end
  end
end
