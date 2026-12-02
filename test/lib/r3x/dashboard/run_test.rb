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

  test "recent skips the database when no workflow classes are visible" do
    sql_events = []
    subscriber = ->(event) { sql_events << event.payload[:sql] unless event.payload[:name] == "SCHEMA" }

    runs = ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      Dashboard::Run.recent(limit: 10, class_names: [nil, " "]).with_first_attempt.includes(:waiting_claim).to_a
    end

    assert_empty runs
    assert_empty sql_events
  end

  test "SQL filters and activity ordering match the persisted GoodJob states" do
    created_at = 10.minutes.ago
    times = {
      "failed"    => 8.minutes.ago,
      "finished"  => 7.minutes.ago,
      "running"   => 6.minutes.ago,
      "queued"    => 5.minutes.ago,
      "blocked"   => 4.minutes.ago,
      "sleeping"  => 3.minutes.ago,
      "scheduled" => 30.minutes.from_now,
    }
    attributes_by_status = {
      "failed"    => { finished_at: times.fetch("failed"), error: "boom" },
      "finished"  => { finished_at: times.fetch("finished") },
      "running"   => { performed_at: times.fetch("running") },
      "queued"    => { scheduled_at: times.fetch("queued"), error: "Previous attempt" },
      "blocked"   => { updated_at: times.fetch("blocked") },
      "sleeping"  => { updated_at: times.fetch("sleeping"), scheduled_at: 20.minutes.from_now },
      "scheduled" => { scheduled_at: times.fetch("scheduled") },
    }
    run_ids = attributes_by_status.to_h do |status, attributes|
      job = DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], created_at:, **attributes)
      DashboardJobRows.block_job!(job_id: job.id) if status == "blocked"
      job.update_columns(serialized_params: job.serialized_params.merge("resumptions" => 1), updated_at: times.fetch(status)) if status == "sleeping"

      run = Dashboard::Run.find(job.id)

      assert_equal status, run.status
      assert_equal times.fetch(status).to_i, run.recorded_at.to_i
      assert_equal [job.id], Dashboard::Run.for_status(status).ids
      [status, job.id]
    end

    expected_ids = times.sort_by { |_, time| time }.reverse.map { |status, _| run_ids.fetch(status) }

    assert_equal expected_ids, Dashboard::Run.recent(limit: 10, class_names: [WORKFLOW_JOB_CLASS_NAME]).map(&:id)
  end

  test "recent runs break equal timestamps by job id" do
    created_at = 5.minutes.ago
    finished_at = 1.minute.ago
    jobs = 3.times.map do
      DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], created_at:, finished_at:)
    end

    assert_equal jobs.map(&:id).sort.reverse, Dashboard::Run.recent(limit: 10, class_names: [WORKFLOW_JOB_CLASS_NAME]).map(&:id)
  end

  test "workflow payload helpers parse serialized workflow arguments" do
    raw_arguments = DashboardJobRows.serialized_job_payload(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:abc123", { trigger_payload: { "id" => "42" } }],
    )
    run = Dashboard::Run.new(serialized_params: raw_arguments)

    assert_equal ["schedule:abc123", { trigger_payload: { "id" => "42" } }], run.workflow_arguments
    assert_equal "schedule:abc123", run.trigger_key
    assert_equal({ "id" => "42" }, run.trigger_payload)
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
    request_id = Dashboard::Run.enqueue_direct!(
      class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:abc123", { trigger_payload: { "id" => "42" } }],
      queue_name: "critical",
      priority: 7,
    )
    job = Dashboard::EnqueueRequest.find(request_id)

    assert_equal "R3x::Workflow::EnqueueJob", job.class_name
    assert_equal "critical", job.queue_name
    assert_equal 7, job.priority
    assert_equal WORKFLOW_JOB_CLASS_NAME, job.workflow_arguments.first
    assert_equal ["schedule:abc123", { trigger_payload: { "id" => "42" } }], job.workflow_arguments.second
    assert_equal "queued", job.status
  end

  test "enqueue_direct! maps framework enqueue errors to dashboard error" do
    output = capture_logged_output do
      GoodJob::Job.stubs(:enqueue).raises(ActiveRecord::StatementInvalid, "boom")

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
    assert_includes output, "error_class=ActiveRecord::StatementInvalid"
    assert_includes output, "error_message=boom"
  end

  test "latest_activity_candidates keeps the latest candidate per class" do
    other_workflow_class_name = DashboardTestWorkflows.ensure_class("OtherWorkflow")

    old_failed_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:old_failed"],
      created_at: 20.minutes.ago,
      updated_at: 20.minutes.ago,
    )
    DashboardJobRows.fail_job!(job_id: old_failed_job.id, error: "old", created_at: 20.minutes.ago)

    latest_failed_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: ["schedule:latest_failed"],
      created_at: 10.minutes.ago,
      updated_at: 10.minutes.ago,
    )
    DashboardJobRows.fail_job!(job_id: latest_failed_job.id, error: "latest", created_at: 1.minute.ago)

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
    DashboardJobRows.fail_job!(job_id: other_failed_job.id, error: "other", created_at: 3.minutes.ago)

    unrelated_job = DashboardJobRows.create_job!(
      job_class_name: "CleanupJob",
      arguments: ["tmp/cache"],
      created_at: 30.seconds.ago,
      updated_at: 30.seconds.ago,
    )
    DashboardJobRows.fail_job!(job_id: unrelated_job.id, error: "cleanup", created_at: 30.seconds.ago)

    candidate_ids = Dashboard::Run
      .latest_activity_candidates(class_names: [WORKFLOW_JOB_CLASS_NAME, other_workflow_class_name])
      .map(&:id)

    assert_includes candidate_ids, latest_failed_job.id
    assert_not_includes candidate_ids, finished_job.id
    assert_includes candidate_ids, other_failed_job.id
    assert_not_includes candidate_ids, old_failed_job.id
    assert_not_includes candidate_ids, unrelated_job.id
  end
end
