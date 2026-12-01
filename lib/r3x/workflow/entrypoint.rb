# frozen_string_literal: true

module R3x
  module Workflow
    module Entrypoint
      extend self

      def jobs_boot_action(solid_queue_in_puma: nil)
        enabled?(solid_queue_in_puma) ? :load : :load_and_schedule
      end

      def boot_server!(solid_queue_in_puma: R3x::Env.fetch("SOLID_QUEUE_IN_PUMA") || true, boot: Boot)
        return unless enabled?(solid_queue_in_puma)

        boot.load_and_schedule!
      end

      def start_jobs!(argv: ARGV, env: ENV, boot: Boot, cli: SolidQueue::Cli)
        dispatch_boot!(jobs_boot_action(solid_queue_in_puma: env["SOLID_QUEUE_IN_PUMA"]), boot:)
        cli.start(argv)
      end

      def start_jobs_worker!(argv: ARGV, env: ENV, boot: Boot, cli: SolidQueue::Cli)
        env["SOLID_QUEUE_CONFIG"] = "config/queue.worker.yml"
        env["SOLID_QUEUE_SKIP_RECURRING"] = "true"

        boot.load!
        cli.start(argv)
      end

      def start_jobs_scheduler!(argv: ARGV, env: ENV, boot: Boot, cli: SolidQueue::Cli)
        env["SOLID_QUEUE_CONFIG"] = "config/queue.scheduler.yml"
        env["SOLID_QUEUE_SKIP_RECURRING"] = "false"

        boot.load_and_schedule!
        cli.start(argv)
      end

      private

      def dispatch_boot!(action, boot:)
        case action
        when :load then boot.load!
        when :load_and_schedule then boot.load_and_schedule!
        else
          raise ArgumentError, "Unsupported boot action: #{action}"
        end
      end

      def enabled?(value)
        R3x::Env.parse_boolean("SOLID_QUEUE_IN_PUMA", value, false)
      end
    end
  end
end
