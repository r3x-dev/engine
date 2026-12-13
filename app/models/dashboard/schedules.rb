# frozen_string_literal: true

module Dashboard
  class Schedules < ActiveSupport::CurrentAttributes
    include R3x::Concerns::Logger

    SCHEMA = Concurrent::Delay.new do
      R3x::GemLoader.require("json_schemer")
      JSONSchemer.schema({
        "type"  => "array",
        "items" => {
          "type"                 => "object",
          "required"             => R3x::RecurringTask.members.map(&:to_s),
          "additionalProperties" => false,
          "properties"           => {
            "key"        => { "type" => "string" },
            "class_name" => { "type" => "string", "pattern" => "^Workflows::[^/.\\s]+$" },
            "schedule"   => { "type" => "string", "minLength" => 1 },
            "queue_name" => { "type" => "string", "pattern" => "\\S" },
            "priority"   => { "type" => %w[integer null] },
          },
        },
      })
    end
    private_constant :SCHEMA

    attribute :tasks, :unavailable

    def all
      self.tasks ||= R3x::Env.fetch_boolean("R3X_JOBS_IN_PUMA", true) ? R3x::RecurringTasksConfig.dashboard_tasks : remote_tasks
    end

    def for_trigger(workflow_key:, trigger_key:)
      all.find { |task| task.workflow_key == workflow_key && task.trigger_key == trigger_key }
    end

    private

    def remote_tasks
      url = R3x::Env.fetch!("R3X_SCHEDULER_URL")
      client = HTTPX.with(resolver_options: { timeouts: [1] }, timeout: { request_timeout: 1 })
      response = client.get("#{url.delete_suffix("/")}/schedules").raise_for_status
      raise ArgumentError, "Unexpected schedule status" unless response.status == 200

      rows = response.json
      raise ArgumentError, "Invalid schedule response" unless SCHEMA.value!.valid?(rows)

      rows.map do |row|
        R3x::Validators::Cron.validate!(row.fetch("schedule"))
        task = R3x::RecurringTask.new(**row.symbolize_keys)
        raise ArgumentError, "Mismatched workflow key" unless task.workflow_key == task.class_name.demodulize.underscore

        task
      end
    rescue HTTPX::Error, URI::InvalidURIError, MultiJSON::ParseError, JSON::ParserError, ArgumentError => error
      logger.warn "Schedules unavailable error_class=#{error.class}"
      self.unavailable = true
      []
    end
  end
end
