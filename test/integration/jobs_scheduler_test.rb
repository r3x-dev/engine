# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "socket"

class JobsSchedulerTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup { TestDbCleanup.clear_runtime_tables! }
  teardown { TestDbCleanup.clear_runtime_tables! }

  test "replacing the scheduler retires a trigger and skips occurrences missed while offline" do
    run_scheduler("old", "queue_as { :dynamic }")
    original = occurrences("old")
    retained = occurrences("retained")

    assert_equal ["prod_default"], GoodJob::Job.where(cron_key: cron_key("old")).distinct.pluck(:queue_name)

    # Leave an entire occurrence between the two scheduler processes.
    missed_at = Time.current.change(usec: 0) + 1.second
    sleep 1.1
    run_scheduler("new", "queue_as :critical")

    assert_equal original, occurrences("old")
    assert_not_includes occurrences("retained"), missed_at
    assert_operator occurrences("retained").size, :>, retained.size
    assert_operator occurrences("new").first, :>, missed_at
    assert_equal ["prod_critical"], GoodJob::Job.where(cron_key: cron_key("new")).distinct.pluck(:queue_name)
    assert_empty GoodJob::Execution.all
  end

  test "a combined jobs process also serves schedules on its GoodJob probe" do
    run_scheduler("combined", "queue_as :reports", command: %w[bin/jobs start --queues=unused])

    assert_empty GoodJob::Execution.all
  end

  private

  def cron_key(key)
    "workflow:clock:schedule:#{key}"
  end

  def occurrences(key)
    GoodJob::Job.uncached do
      GoodJob::Job.where(cron_key: cron_key(key)).order(:cron_at).pluck(:cron_at)
    end
  end

  def run_scheduler(key, queue, command: %w[bin/jobs-scheduler])
    Dir.mktmpdir do |directory|
      pack = File.join(directory, "clock")
      Dir.mkdir(pack)
      File.write(File.join(pack, "workflow.rb"), <<~RUBY)
        module Workflows
          class Clock < R3x::Workflow::Base
            self.queue_name_prefix = "prod"
            #{queue}
            trigger :schedule, key: :retained, cron: "* * * * * *"
            trigger :schedule, key: :#{key}, cron: "* * * * * *"
          end
        end
      RUBY

      log = File.join(directory, "scheduler.log")
      port = TCPServer.open("127.0.0.1", 0) { |socket| socket.addr[1] }
      env = {
        "GOOD_JOB_PROBE_PORT"                   => port.to_s,
        "RAILS_ENV"                             => "production",
        "R3X_DATABASE_URL"                      => ActiveRecord::Base.connection_db_config.url,
        "R3X_WORKFLOW_PATHS"                    => directory,
        "R3X_DRY_RUN"                           => "true",
        "R3X_SKIP_VAULT_ENV_LOAD"               => "true",
        "SECRET_KEY_BASE"                       => "scheduler-test-secret",
        "GOOD_JOB_CRON_GRACEFUL_RESTART_PERIOD" => nil,
        "GOOD_JOB_ADVISORY_LOCK_HEARTBEAT"      => "true",
      }
      previous_count = occurrences("retained").size
      pid = Process.spawn(env, *command, out: log, err: %i[child out])
      process = Process.detach(pid)
      begin
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30
        until occurrences(key).any? && occurrences("retained").size > previous_count && scheduler_active? && probe_listening?(port)
          flunk File.read(log) if !process.alive? || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

          sleep 0.1
        end
        check_schedules(port, key)
      ensure
        Process.kill("TERM", pid) if process.alive?
        unless process.join(20)
          Process.kill("KILL", pid)
          process.join
        end
      end

      assert_predicate process.value, :success?, File.read(log)
    end
  end

  def probe_listening?(port)
    TCPSocket.open("127.0.0.1", port) { true }
  rescue Errno::ECONNREFUSED
    false
  end

  def check_schedules(port, key)
    url = "http://127.0.0.1:#{port}"
    WebMock.disable_net_connect!(allow: url)

    assert_equal "OK", HTTPX.get("#{url}/status").raise_for_status.to_s
    assert_equal 404, HTTPX.post("#{url}/schedules").status
    entries = HTTPX.get("#{url}/schedules").raise_for_status.json

    assert_equal [cron_key(key), cron_key("retained")].sort, entries.pluck("key").sort
    assert_equal %w[class_name key priority queue_name schedule], entries.first.keys.sort
    with_env("R3X_JOBS_IN_PUMA" => "false", "R3X_SCHEDULER_URL" => url) do
      tasks = Dashboard::Schedules.new.all

      assert_equal entries.pluck("key"), tasks.map(&:key)
      assert_equal GoodJob::Job.where(cron_key: cron_key(key)).distinct.pluck(:queue_name), tasks.map(&:queue_name).uniq
    end
  ensure
    WebMock.disable_net_connect!
  end

  def scheduler_active?
    GoodJob::Process.uncached do
      GoodJob::Process.active.any? { |record| record.state.fetch("cron_enabled") }
    end
  end
end
