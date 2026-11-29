# frozen_string_literal: true

require "test_helper"

class Dashboard::RunTest < ActiveSupport::TestCase
  WORKFLOW_JOB_CLASS_NAME = DashboardTestWorkflows.ensure_class("TestWorkflow").freeze

  setup do
    TestDbCleanup.clear_runtime_tables!
  end

  teardown do
    TestDbCleanup.clear_runtime_tables!
  end

  test "latest activity propagates database errors instead of hiding run history" do
    error = ActiveRecord::StatementInvalid.new("Latest activity query failed")
    Dashboard::Run.stubs(:dashboard_visible).raises(error)

    raised = assert_raises(ActiveRecord::StatementInvalid) do
      Dashboard::Run.latest_activity_candidates(class_names: [WORKFLOW_JOB_CLASS_NAME])
    end

    assert_same error, raised
  end

  test "recent ids skips the database when no workflow classes are visible" do
    sql_events = []
    subscriber = ->(event) { sql_events << event.payload[:sql] unless event.payload[:name] == "SCHEMA" }

    ids = ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      Dashboard::Run.recent_ids(limit: 10, class_names: [nil, " "])
    end

    assert_empty ids
    assert_empty sql_events
  end

  test "latest outcomes skip the database when no workflow classes are visible" do
    sql_events = []
    subscriber = ->(event) { sql_events << event.payload[:sql] unless event.payload[:name] == "SCHEMA" }

    outcomes = ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      Dashboard::Run.latest_outcome_candidates(class_names: [nil, " "])
    end

    assert_empty outcomes
    assert_empty sql_events
  end

  test "latest outcomes follow terminal time across classes and queues and exclude unrelated jobs" do
    other_class_name = DashboardTestWorkflows.ensure_class("OtherWorkflow")
    late_failure = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], queue_name: "slow", created_at: 1.day.ago,
    )
    SolidQueue::FailedExecution.create!(job_id: late_failure.id, error: "late failure", created_at: 1.minute.ago)
    DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], queue_name: "fast", created_at: 5.minutes.ago, finished_at: 2.minutes.ago,
    )
    other_outcome = DashboardJobRows.create_job!(
      job_class_name: other_class_name, arguments: [], created_at: 3.minutes.ago, finished_at: 1.minute.ago,
    )
    DashboardJobRows.create_job!(
      job_class_name: "R3x::Workflow::EnqueueJob", arguments: [], finished_at: Time.current,
    )

    candidates = Dashboard::Run.latest_outcome_candidates(class_names: [WORKFLOW_JOB_CLASS_NAME, other_class_name])

    assert_equal [late_failure.id, other_outcome.id].sort, candidates.map(&:id).sort
  end

  test "latest outcomes break terminal timestamp ties by id and keep blank identities separate" do
    finished_at = 1.minute.ago
    jobs = [nil, "", " "].map do |active_job_id|
      DashboardJobRows.create_job!(
        job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], active_job_id:, created_at: 5.minutes.ago, finished_at:,
      )
    end
    DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], active_job_id: " ")

    candidates = Dashboard::Run.latest_outcome_candidates(class_names: [WORKFLOW_JOB_CLASS_NAME])

    assert_equal [jobs.last.id], candidates.map(&:id)
  end

  test "latest outcomes propagate database failures" do
    error = ActiveRecord::StatementInvalid.new("Outcome query failed")
    Dashboard::Run.stubs(:dashboard_visible).raises(error)

    raised = assert_raises(ActiveRecord::StatementInvalid) do
      Dashboard::Run.latest_outcome_candidates(class_names: [WORKFLOW_JOB_CLASS_NAME])
    end

    assert_same error, raised
  end

  test "status and recorded_at resolve across dashboard-visible execution states" do
    failed_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:failed"],
      created_at: 10.minutes.ago,
      updated_at: 9.minutes.ago,
    )
    failed_at = 8.minutes.ago
    SolidQueue::FailedExecution.create!(job_id: failed_job.id, error: "boom", created_at: failed_at)

    finished_at = 7.minutes.ago
    finished_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:finished"],
      finished_at:,
      created_at: 9.minutes.ago,
      updated_at: finished_at,
    )

    running_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:running"],
      created_at: 8.minutes.ago,
      updated_at: 7.minutes.ago,
    )
    running_at = 6.minutes.ago
    claim_job!(running_job, claimed_at: running_at)

    queued_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:queued"],
      created_at: 7.minutes.ago,
      updated_at: 7.minutes.ago,
    )
    queued_at = 5.minutes.ago
    SolidQueue::ReadyExecution.find_by!(job_id: queued_job.id).update!(created_at: queued_at)

    blocked_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:blocked"],
      concurrency_key: "demo-key",
      created_at: 6.minutes.ago,
      updated_at: 6.minutes.ago,
    )
    SolidQueue::ReadyExecution.find_by!(job_id: blocked_job.id).destroy!
    blocked_at = 4.minutes.ago
    SolidQueue::BlockedExecution.create!(job_id: blocked_job.id, queue_name: "default", priority: 0, concurrency_key: "demo-key", expires_at: 1.hour.from_now, created_at: blocked_at)

    scheduled_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:scheduled"],
      created_at: 5.minutes.ago,
      updated_at: 5.minutes.ago,
      scheduled_at: 3.minutes.ago,
    )
    scheduled_at = 2.minutes.ago
    SolidQueue::ScheduledExecution.create!(
      job_id: scheduled_job.id,
      queue_name: scheduled_job.queue_name,
      priority: scheduled_job.priority,
      scheduled_at:,
      created_at: 5.minutes.ago,
    )

    sleeping_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:sleeping"],
      created_at: 4.minutes.ago,
      updated_at: 4.minutes.ago,
      scheduled_at: 30.minutes.from_now,
    )
    sleeping_job.update!(arguments: sleeping_job.arguments.merge("resumptions" => 1))
    SolidQueue::ReadyExecution.where(job_id: sleeping_job.id).delete_all
    sleeping_at = 3.minutes.ago
    SolidQueue::ScheduledExecution.find_or_initialize_by(job_id: sleeping_job.id).update!(
      queue_name: sleeping_job.queue_name,
      priority: sleeping_job.priority,
      scheduled_at: sleeping_job.scheduled_at,
      created_at: sleeping_at,
    )

    fallback_queued_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:fallback"],
      created_at: 4.minutes.ago,
      updated_at: 4.minutes.ago,
    )
    SolidQueue::ReadyExecution.find_by!(job_id: fallback_queued_job.id).destroy!

    runs = Dashboard::Run.where(id: [
      failed_job.id,
      finished_job.id,
      running_job.id,
      queued_job.id,
      blocked_job.id,
      scheduled_job.id,
      sleeping_job.id,
      fallback_queued_job.id,
    ]).with_execution_associations.index_by(&:id)

    assert_equal "failed", runs.fetch(failed_job.id).status
    assert_equal failed_at.to_i, runs.fetch(failed_job.id).recorded_at.to_i

    assert_equal "finished", runs.fetch(finished_job.id).status
    assert_equal finished_at.to_i, runs.fetch(finished_job.id).recorded_at.to_i

    assert_equal "running", runs.fetch(running_job.id).status
    assert_equal running_at.to_i, runs.fetch(running_job.id).recorded_at.to_i

    assert_equal "queued", runs.fetch(queued_job.id).status
    assert_equal queued_at.to_i, runs.fetch(queued_job.id).recorded_at.to_i

    assert_equal "blocked", runs.fetch(blocked_job.id).status
    assert_equal blocked_at.to_i, runs.fetch(blocked_job.id).recorded_at.to_i

    assert_equal "scheduled", runs.fetch(scheduled_job.id).status
    assert_equal scheduled_job.scheduled_at.to_i, runs.fetch(scheduled_job.id).recorded_at.to_i

    assert_equal "sleeping", runs.fetch(sleeping_job.id).status
    assert_equal sleeping_at.to_i, runs.fetch(sleeping_job.id).recorded_at.to_i

    assert_equal "queued", runs.fetch(fallback_queued_job.id).status
    assert_equal fallback_queued_job.created_at.to_i, runs.fetch(fallback_queued_job.id).recorded_at.to_i

    assert_equal [sleeping_job.id], Dashboard::Run.for_status("sleeping").pluck(:id)
    assert_not_includes Dashboard::Run.for_status("scheduled").pluck(:id), sleeping_job.id

    ordered_runs = runs.values.sort_by { |run| [run.recorded_at, run.id] }.reverse

    assert_equal ordered_runs.map(&:id), Dashboard::Run.recent_ids(limit: 10, class_names: [WORKFLOW_JOB_CLASS_NAME])
    Dashboard::Run::STATUSES.each do |status|
      expected_ids = ordered_runs.select { |run| run.status == status }.map(&:id)

      assert_equal expected_ids, Dashboard::Run.recent_ids(limit: 10, class_names: [WORKFLOW_JOB_CLASS_NAME], status:)
    end
  end

  test "logical selection keeps blank job identities separate and breaks timestamp ties by id" do
    created_at = 5.minutes.ago
    finished_at = 1.minute.ago
    jobs = [nil, "", " ", "same-run", "same-run"].map do |active_job_id|
      DashboardJobRows.create_job!(
        job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], active_job_id:, created_at:, finished_at:,
      )
    end

    assert_equal [jobs.last.id, *jobs.first(3).reverse.map(&:id)],
      Dashboard::Run.recent_ids(limit: 10, class_names: [WORKFLOW_JOB_CLASS_NAME])
  end

  test "logical selection preserves status precedence across mixed fragments" do
    scenarios = [
      %w[failed running running],
      %w[failed sleeping sleeping],
      %w[failed blocked failed],
      %w[failed finished failed],
      %w[queued finished sleeping],
    ]
    expected_ids_by_status = Hash.new { |hash, key| hash[key] = [] }
    scenarios.each_with_index do |(first_status, last_status, expected_status), index|
      active_job_id = "mixed-status-#{index}"
      first = DashboardJobRows.create_job!(
        job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], active_job_id:, created_at: 5.minutes.ago,
      )
      SolidQueue::FailedExecution.create!(job_id: first.id, error: "failure") if first_status == "failed"
      last = DashboardJobRows.create_job!(
        job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], active_job_id:, created_at: 2.minutes.ago,
      )
      last.update!(arguments: last.arguments.merge("resumptions" => 1))
      case last_status
      when "running"
        claim_job!(last, claimed_at: 1.minute.ago)
      when "finished"
        last.update!(finished_at: 1.minute.ago)
      when "blocked"
        last.update!(concurrency_key: active_job_id)
        SolidQueue::ReadyExecution.where(job_id: last.id).delete_all
        SolidQueue::BlockedExecution.create!(
          job_id: last.id, queue_name: "default", priority: 0, concurrency_key: active_job_id, expires_at: 1.hour.from_now,
        )
      when "sleeping"
        # A queued continuation is sleeping until a worker claims it.
      end
      expected_ids_by_status[expected_status] << last.id
    end

    Dashboard::Run::STATUSES.each do |status|
      ids = Dashboard::Run.recent_ids(limit: 10, class_names: [WORKFLOW_JOB_CLASS_NAME], status:)

      assert_equal expected_ids_by_status[status].sort, ids.sort
    end
  end

  test "workflow payload helpers parse serialized workflow arguments" do
    raw_arguments = DashboardJobRows.serialized_job_payload(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:abc123", { trigger_payload: { "id" => "42" } }],
    )
    run = Dashboard::Run.new(arguments: raw_arguments)

    assert_equal ["schedule:abc123", { trigger_payload: { "id" => "42" } }], run.workflow_arguments
    assert_equal "schedule:abc123", run.trigger_key
    assert_equal({ "id" => "42" }, run.trigger_payload)
  end

  test "resumptions SQL follows the active database adapter" do
    case Dashboard::Run.connection.adapter_name
    when /sqlite/i

      assert_includes Dashboard::Run.resumptions_positive_sql, "json_extract"
    when /postgres/i

      assert_equal(
        %(COALESCE(("solid_queue_jobs"."arguments"::jsonb ->> 'resumptions')::integer, 0) > 0),
        Dashboard::Run.resumptions_positive_sql,
      )
    else
      flunk "Unsupported test database adapter: #{Dashboard::Run.connection.adapter_name}"
    end
  end

  test "normalize_arguments symbolized marked keyword hashes" do
    normalized = Dashboard::Run.normalize_arguments(
      "arguments" => [
        "schedule:abc123",
        {
          "trigger_payload"    => { "id" => "99", "_aj_symbol_keys" => [] },
          "_aj_ruby2_keywords" => ["trigger_payload"],
        },
      ],
    )

    assert_equal(
      {
        "arguments" => ["schedule:abc123", { trigger_payload: { "id" => "99" } }],
      },
      normalized,
    )
  end

  test "enqueue_direct! persists a worker admission request with active job payload" do
    job = Dashboard::Run.enqueue_direct!(
      class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:abc123", { trigger_payload: { "id" => "42" } }],
      queue_name: "critical",
      priority: 7,
    )

    assert_equal "R3x::Workflow::EnqueueJob", job.class_name
    assert_equal "critical", job.queue_name
    assert_equal 7, job.priority
    assert_equal WORKFLOW_JOB_CLASS_NAME, job.workflow_arguments.first
    assert_equal ["schedule:abc123", { trigger_payload: { "id" => "42" } }], job.workflow_arguments.second
    assert SolidQueue::ReadyExecution.exists?(job_id: job.id)
  end

  test "enqueue_direct! maps framework enqueue errors to dashboard error" do
    output = capture_logged_output do
      SolidQueue::Job.stubs(:enqueue).raises(SolidQueue::Job::EnqueueError, "boom")

      error = assert_raises(Dashboard::Run::EnqueueError) do
        Dashboard::Run.enqueue_direct!(
          class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: ["schedule:abc123"],
          queue_name: "critical",
          priority: 7,
        )
      end

      assert_includes error.message, "Direct workflow enqueue failed"
    end

    assert_includes output, "Dashboard direct enqueue failed"
    assert_includes output, "error_class=SolidQueue::Job::EnqueueError"
  end

  test "latest_activity_candidates keeps the latest candidate per class and status" do
    other_workflow_class_name = DashboardTestWorkflows.ensure_class("OtherWorkflow")

    old_failed_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:old_failed"],
      created_at: 20.minutes.ago,
      updated_at: 20.minutes.ago,
    )
    SolidQueue::FailedExecution.create!(job_id: old_failed_job.id, error: "old", created_at: 20.minutes.ago)

    latest_failed_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:latest_failed"],
      created_at: 10.minutes.ago,
      updated_at: 10.minutes.ago,
    )
    SolidQueue::FailedExecution.create!(job_id: latest_failed_job.id, error: "latest", created_at: 1.minute.ago)

    finished_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:finished"],
      finished_at: 2.minutes.ago,
      created_at: 12.minutes.ago,
      updated_at: 2.minutes.ago,
    )

    other_failed_job = DashboardJobRows.create_job!(
      job_class_name: other_workflow_class_name,
      arguments: ["schedule:other"],
      created_at: 5.minutes.ago,
      updated_at: 5.minutes.ago,
    )
    SolidQueue::FailedExecution.create!(job_id: other_failed_job.id, error: "other", created_at: 3.minutes.ago)

    unrelated_job = DashboardJobRows.create_job!(
      job_class_name: "CleanupJob",
      arguments: ["tmp/cache"],
      created_at: 30.seconds.ago,
      updated_at: 30.seconds.ago,
    )
    SolidQueue::FailedExecution.create!(job_id: unrelated_job.id, error: "cleanup", created_at: 30.seconds.ago)

    candidate_ids = Dashboard::Run
      .latest_activity_candidates(class_names: [WORKFLOW_JOB_CLASS_NAME, other_workflow_class_name])
      .map(&:id)

    assert_includes candidate_ids, latest_failed_job.id
    assert_includes candidate_ids, finished_job.id
    assert_includes candidate_ids, other_failed_job.id
    assert_not_includes candidate_ids, old_failed_job.id
    assert_not_includes candidate_ids, unrelated_job.id
  end

  private

  def claim_job!(job, claimed_at:)
    process = SolidQueue::Process.create!(
      kind: "Worker",
      last_heartbeat_at: Time.current,
      pid: Process.pid,
      hostname: "test",
      metadata: "{}",
      name: "test-worker-#{job.id}",
      created_at: Time.current,
    )

    SolidQueue::ClaimedExecution.create!(job_id: job.id, process_id: process.id, created_at: claimed_at)
  end
end
