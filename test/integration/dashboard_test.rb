# frozen_string_literal: true

require "test_helper"
require_relative "../fixtures/workflows/admission_workflow/workflow"
require_relative "../fixtures/workflows/continuable_workflow/workflow"

class DashboardTest < ActionDispatch::IntegrationTest
  include DashboardTestWorkflows
  include ActiveJob::TestHelper

  WORKFLOW_JOB_CLASS_NAME = DashboardTestWorkflows.ensure_class("TestWorkflow").freeze

  setup do
    clear_tables
    clear_enqueued_jobs
    @trigger = "schedule:abc123".freeze
    stub_schedule(
      key: "workflow:test_workflow:#{@trigger}",
      schedule: "0 * * * *",
      class_name: WORKFLOW_JOB_CLASS_NAME,
      queue_name: "default",
    )
    @job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: [@trigger],
      active_job_id: "4595d6c0-81a5-5798-ac63-88e65a14ca2c",
      finished_at: 1.minute.ago,
      created_at: 10.minutes.ago,
      updated_at: 1.minute.ago,
    )
  end

  test "root renders overview dashboard" do
    get "/"

    assert_response :success
    assert_includes response.body, "R3x Dashboard"
    assert_includes response.body, "Overview"
    assert_includes response.body, "Needs attention"
    assert_includes response.body, "Recent runs"
    assert_includes response.body, "View failing runs"
    assert_includes response.body, "View all runs"
    assert_includes response.body, "/workflow-runs?status=failed"
    assert_includes response.body, "/workflow-runs"
    assert_select 'link[rel="icon"][href^="data:image/svg+xml;base64,"]', count: 1
  end

  test "root overview links mobile recent runs directly to run details" do
    get "/"

    assert_response :success
    assert_select ".overview-recent-runs-table tbody tr", count: 1
    assert_select ".overview-recent-runs-list > li", count: 1 do
      assert_select "a[href=?]", "/workflow-runs/#{@job.id}", count: 1 do
        assert_select ".overview-recent-run-title", text: "Test Workflow"
        assert_select ".pill-row", text: /Finished/
        assert_select ".meta", text: /\d{2}:\d{2}/
      end
    end
  end

  test "empty recent runs shows one shared message" do
    clear_tables

    get "/"

    assert_response :success
    assert_select ".overview-recent-runs .empty", count: 1,
      text: "No recent workflow runs are visible yet."
    assert_select ".overview-recent-runs-list", count: 0
    assert_select ".overview-recent-runs-table", count: 0
  end

  test "dashboard pages render successfully with an empty database" do
    clear_tables

    ["/", "/workflows", "/workflow-runs"].each do |path|
      get path

      assert_response :success
    end
  end

  test "workflow history propagates database errors instead of rendering empty results" do
    error = ActiveRecord::StatementInvalid.new("Workflow history query failed")
    Dashboard::Run.stubs(:dashboard_visible).raises(error)

    raised = assert_raises(ActiveRecord::StatementInvalid) do
      get "/workflow-runs"
    end

    assert_same error, raised
  end

  test "root overview limits recent runs to 10" do
    11.times do |index|
      created_at = (index + 2).minutes.ago

      create_dashboard_workflow(
        workflow_key: "workflow_#{index}",
        trigger_key: "schedule:#{index}",
        run_status: "finished",
        recorded_at: created_at + 30.seconds,
      )
    end

    get "/"

    assert_response :success
    assert_equal 10, css_select(".overview-recent-runs-table tbody tr").size
    assert_not_includes response.body, "Workflow shortcuts"
  end

  test "overview and history include older runs after many resumptions" do
    resumed_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [@trigger], created_at: 1.minute.ago, finished_at: 1.second.ago,
    )
    15.times do |index|
      resumed_job.executions.create!(created_at: (30 - index).seconds.ago, finished_at: (29 - index).seconds.ago)
    end

    get "/"

    assert_response :success
    assert_equal 2, css_select(".overview-recent-runs-table tbody tr").size
    assert_includes response.body, "/workflow-runs/#{@job.id}"

    get "/workflow-runs"

    assert_response :success
    assert_includes response.body, "/workflow-runs/#{@job.id}"
  end

  test "root overview recent runs are ordered by observed activity, not enqueue time" do
    clear_tables

    long_running_job = create_dashboard_workflow(
      workflow_key: "slow_workflow",
      trigger_key: "schedule:slow",
      run_status: "finished",
      recorded_at: 5.seconds.ago,
    )

    12.times do |index|
      finished_at = (20 - index).minutes.ago

      create_dashboard_workflow(
        workflow_key: "workflow_#{index}",
        trigger_key: "schedule:#{index}",
        run_status: "finished",
        recorded_at: finished_at,
      )
    end

    get "/"

    assert_response :success
    first_row_text = css_select(".overview-recent-runs-table tbody tr").first.text

    assert_includes first_row_text, "Slow Workflow"
    assert_includes response.body, "/workflow-runs/#{long_running_job.id}"
    assert_equal 10, css_select(".overview-recent-runs-table tbody tr").size
  end

  test "root overview keeps ten recent visible runs when newer unrelated rows exist" do
    clear_tables

    60.times do |index|
      finished_at = (index + 1).minutes.ago

      DashboardJobRows.create_job!(
        job_class_name: "CleanupJob",
        arguments: ["tmp/#{index}"],
        finished_at:,
        created_at: finished_at - 30.seconds,
        updated_at: finished_at,
      )
    end

    10.times do |index|
      finished_at = (90 + index).minutes.ago

      create_dashboard_workflow(
        workflow_key: "visible_workflow#{index}",
        trigger_key: "schedule:visible:#{index}",
        run_status: "finished",
        recorded_at: finished_at,
      )
    end

    get "/"

    assert_response :success
    assert_equal 10, css_select(".overview-recent-runs-table tbody tr").size
    assert_includes response.body, "Visible Workflow0"
    assert_not_includes response.body, "CleanupJob"
  end

  test "root overview keeps workflow and failure drill-downs inside needs attention cards" do
    failed_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: [@trigger],
      created_at: 5.minutes.ago,
      updated_at: 30.seconds.ago,
    )
    DashboardJobRows.fail_job!(job_id: failed_job.id, error: "boom", created_at: 30.seconds.ago)

    get "/"

    assert_response :success
    assert_includes response.body, "Open workflow"
    assert_includes response.body, "/workflows/test_workflow"
    assert_includes response.body, "Latest failure"
    assert_includes response.body, "/workflow-runs/#{failed_job.id}"
    assert_select ".overview-needs-attention-card .run-heading + .rerun-action" do
      assert_select "form[action=?][method=post] button", "/workflow-runs/#{failed_job.id}/rerun", text: /Rerun from start/
      assert_select "p", text: "Uses the same inputs. Completed steps may run again."
    end
  end

  test "a running recovery keeps the failed result visible without offering another rerun" do
    @job.update!(error: "could not deliver")
    recovery = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [@trigger], **DashboardJobRows.running_at(Time.current),
    )

    get "/"

    assert_select "#needs-attention" do
      assert_select "a[href=?]", "/workflow-runs/#{@job.id}", text: "Latest failure"
      assert_select "a[href=?]", "/workflow-runs/#{recovery.id}", text: /Running/
      assert_select ".overview-error-message", text: "could not deliver"
      assert_select ".rerun-action", count: 0
    end

    ["/workflows", "/workflows/test_workflow"].each do |path|
      get path

      assert_select "a[href=?]", "/workflow-runs/#{@job.id}", text: /Failed/
      assert_select "a[href=?]", "/workflow-runs/#{recovery.id}", text: /Running/
    end
  end

  test "an older sleeping run stays visible beside a newer failure" do
    @job.update!(error: "could not deliver")
    sleeping = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [@trigger], created_at: 20.minutes.ago, scheduled_at: 10.minutes.from_now,
    )
    sleeping.update!(serialized_params: sleeping.serialized_params.merge("resumptions" => 1), updated_at: 5.minutes.ago)

    timezone = "America/New_York"
    with_env("R3X_TIMEZONE" => timezone) { get "/workflows" }

    assert_select "#workflows-catalog tbody a[href=?]", "/workflow-runs/#{sleeping.id}", text: /Sleeping until/ do
      assert_select "time[datetime=?]", sleeping.scheduled_at.in_time_zone(timezone).iso8601
    end
    assert_select "#workflows-catalog tbody a[href=?]", "/workflow-runs/#{@job.id}", text: /Failed/, count: 1

    get "/"

    assert_select "#needs-attention" do
      assert_select "a[href=?]", "/workflow-runs/#{sleeping.id}", text: /Sleeping/
      assert_select "a[href=?]", "/workflow-runs/#{@job.id}", text: "Latest failure"
    end
  end

  test "now highlights a running job and counts only other unfinished runs" do
    running = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], **DashboardJobRows.running_at(1.minute.ago),
    )
    DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [])
    DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], scheduled_at: 1.hour.from_now)

    get "/workflows"

    assert_select "tbody a[href=?]", "/workflow-runs/#{running.id}", text: /Running\s*\+2/

    get "/workflows/test_workflow"

    assert_select ".stats a[href=?]", "/workflow-runs/#{running.id}", text: /Running\s*\+2/
  end

  test "Now treats an interrupted job as queued once GoodJob releases its worker" do
    enqueued_at = 3.minutes.ago
    workflow = { job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], created_at: enqueued_at, scheduled_at: enqueued_at }
    running = DashboardJobRows.create_job!(**workflow, **DashboardJobRows.running_at(2.minutes.ago))
    interrupted = DashboardJobRows.create_job!(**workflow, **DashboardJobRows.running_at(1.minute.ago))
    DashboardJobRows.create_job!(**workflow, scheduled_at: 1.hour.from_now)
    GoodJob::Job.release_process(interrupted.locked_by_id)

    get "/workflows"

    assert_select "tbody a[href=?]", "/workflow-runs/#{running.id}", text: /Running\s*\+2/

    running.update!(finished_at: Time.current, locked_by_id: nil, locked_at: nil)
    get "/workflows"

    assert_select "tbody a[href=?]", "/workflow-runs/#{interrupted.id}", text: /Queued\s*\+1/

    get "/"

    assert_select "a[href=?] strong", "/workflow-runs?status=running", text: "0"
  end

  test "root overview shows a GoodJob failure and its execution backtrace" do
    failed_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: [@trigger],
      created_at: 5.minutes.ago,
      updated_at: 30.seconds.ago,
    )
    DashboardJobRows.fail_job!(
      job_id: failed_job.id,
      error: "HTTPX::HTTPError: the server responded with status 403",
      created_at: 30.seconds.ago,
    )
    failed_job.executions.create!(finished_at: 30.seconds.ago, error_backtrace: ["line one", "line two"])

    get "/"

    assert_response :success
    assert_includes response.body, "HTTPX::HTTPError"
    assert_includes response.body, "the server responded with status 403"
    assert_includes response.body, "Backtrace (2 frames)"
    assert_not_includes response.body, "&quot;exception_class&quot; =&gt;"
  end

  test "root overview orders needs attention by actual failure time, not later heartbeat time" do
    clear_tables

    create_dashboard_workflow(
      workflow_key: "stale_failure_workflow",
      trigger_key: "schedule:stale",
      run_status: "failed",
      recorded_at: 2.days.ago,
    )
    create_dashboard_workflow(
      workflow_key: "recent_failure_workflow",
      trigger_key: "schedule:recent",
      run_status: "failed",
      recorded_at: 10.minutes.ago,
    )

    get "/"

    assert_response :success
    first_card = css_select(".overview-needs-attention-card").first

    assert_includes first_card.text, "Recent Failure Workflow"
    assert_includes response.body, "Failed "
  end

  test "workflow detail renders trigger and recent runs" do
    with_env("R3X_LOGS_PROVIDER" => nil) do
      get "/workflows/test_workflow"

      assert_response :success
      assert_includes response.body, "Overview"
      assert_includes response.body, "View all runs"
      assert_select ".stats .stat", text: /Now\s*—/
      assert_includes response.body, "Last result"
      assert_includes response.body, "Triggers"
      assert_includes response.body, @trigger
      assert_includes response.body, "Run now"
      assert_not_includes response.body, "Recent logs"
    end
  end

  test "workflow detail shows latest failure shortcut when a failed run exists" do
    failed_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: [@trigger],
      created_at: 5.minutes.ago,
      updated_at: 30.seconds.ago,
    )
    DashboardJobRows.fail_job!(job_id: failed_job.id, error: "boom", created_at: 30.seconds.ago)

    get "/workflows/test_workflow"

    assert_response :success
    assert_includes response.body, "Latest failure"
    assert_includes response.body, "/workflow-runs/#{failed_job.id}"
  end

  test "workflows index links the failed result once when nothing is in progress" do
    failed_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: [@trigger],
      created_at: 5.minutes.ago,
      updated_at: 30.seconds.ago,
    )
    DashboardJobRows.fail_job!(job_id: failed_job.id, error: "boom", created_at: 30.seconds.ago)

    get "/workflows"

    assert_response :success
    assert_includes response.body, "Failed"
    assert_includes response.body, 'title="boom"'
    assert_select "tbody a[href=?]", "/workflow-runs/#{failed_job.id}", count: 1
    assert_select "tbody td", text: "—"
  end

  test "workflows index renders sortable headers with anchored links" do
    get "/workflows"

    assert_response :success
    assert_equal ["Workflow", "Last result", "Now", "Next trigger", "Action"], css_select("thead th").map { |header| header.text.strip }
    assert_includes response.body, 'id="workflows-catalog"'
    assert_includes response.body, 'href="/workflows?direction=asc&amp;sort=workflow#workflows-catalog"'
    assert_includes response.body, 'href="/workflows?direction=desc&amp;sort=health#workflows-catalog"'
    assert_includes response.body, 'href="/workflows?direction=asc&amp;sort=next_trigger#workflows-catalog"'
    assert_includes response.body, 'href="/workflows?direction=desc&amp;sort=last_run#workflows-catalog"'
    assert_includes response.body, 'aria-sort="ascending"'
  end

  test "workflows index toggles the active sort direction on a second click" do
    get "/workflows", params: { sort: "workflow", direction: "asc" }

    assert_response :success
    assert_includes response.body, 'href="/workflows?direction=desc&amp;sort=workflow#workflows-catalog"'
    assert_includes response.body, 'aria-sort="ascending"'

    get "/workflows", params: { sort: "workflow", direction: "desc" }

    assert_response :success
    assert_includes response.body, 'href="/workflows?direction=asc&amp;sort=workflow#workflows-catalog"'
    assert_includes response.body, 'aria-sort="descending"'
  end

  test "workflows index reverses health sort order end to end" do
    clear_tables

    create_dashboard_workflow(workflow_key: "idle_workflow", trigger_key: "schedule:idle")
    create_dashboard_workflow(
      workflow_key: "healthy_workflow",
      trigger_key: "schedule:healthy",
      run_status: "finished",
      recorded_at: 3.minutes.ago,
    )
    create_dashboard_workflow(
      workflow_key: "failed_workflow",
      trigger_key: "schedule:failed",
      run_status: "failed",
      recorded_at: 2.minutes.ago,
    )
    get "/workflows", params: { sort: "health", direction: "desc" }

    assert_response :success
    assert_equal(
      ["Idle Workflow", "Healthy Workflow", "Failed Workflow"],
      css_select("#workflows-catalog tbody tr .title-link").map { |link| link.text.strip },
    )
    assert_includes response.body, 'href="/workflows?direction=asc&amp;sort=health#workflows-catalog"'
    assert_includes response.body, 'aria-sort="descending"'
  end

  test "root overview shows exact card counts while keeping recent runs capped to 10 rows" do
    51.times do |index|
      running_job = DashboardJobRows.create_job!(
        job_class_name: WORKFLOW_JOB_CLASS_NAME,
        arguments: [@trigger],
        created_at: (index + 1).hours.ago,
        updated_at: (index + 1).hours.ago,
      )
      claim_job!(running_job)
    end

    260.times do |index|
      finished_at = (index + 2).minutes.ago

      DashboardJobRows.create_job!(
        job_class_name: WORKFLOW_JOB_CLASS_NAME,
        arguments: [@trigger],
        finished_at:,
        created_at: finished_at - 30.seconds,
        updated_at: finished_at,
      )
    end

    get "/"

    assert_response :success

    cards = css_select(".stats .stat-link").index_by { |card| card.at_css(".label").text.strip }

    assert_equal "0", cards.fetch("Needs attention").at_css("strong").text.strip
    assert_equal "51", cards.fetch("Running now").at_css("strong").text.strip
    assert_equal "312", cards.fetch("Recent activity (24h)").at_css("strong").text.strip
    assert_equal 10, css_select(".overview-recent-runs-table tbody tr").size
  end

  test "recent runs supports filtering" do
    failed_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: [@trigger],
      created_at: 5.minutes.ago,
      updated_at: 30.seconds.ago,
    )
    DashboardJobRows.fail_job!(job_id: failed_job.id, error: "boom", created_at: 30.seconds.ago)

    get "/workflow-runs", params: { workflow: "test_workflow", status: "failed" }

    assert_response :success
    assert_includes response.body, "Runs"
    assert_includes response.body, "Failed"
    assert_includes response.body, "boom"
    assert_equal ["Open run"], css_select("tbody tr td:last-child a.button.subtle").map { |link| link.text.strip }.uniq
    assert_equal ["Open run"], css_select("tbody tr").map { |row| row.css("td").last.text.squish }.uniq
    assert_equal 1, css_select("tbody tr .pill.danger[title='boom']").size
    assert_no_match(/No workflow runs match/, response.body)
  end

  test "workflow run detail shows full error and navigation" do
    with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") do
      failed_job = DashboardJobRows.create_job!(
        job_class_name: WORKFLOW_JOB_CLASS_NAME,
        arguments: [@trigger],
        created_at: 5.minutes.ago,
        updated_at: 30.seconds.ago,
      )
      DashboardJobRows.fail_job!(job_id: failed_job.id, error: "boom\nstack line 1\nstack line 2", created_at: 30.seconds.ago)

      stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
        .to_return(status: 200, body: "")

      get "/workflow-runs/#{failed_job.id}"

      assert_response :success
      assert_includes response.body, "Failure summary"
      assert_includes response.body, "Full error"
      assert_includes response.body, "Logs"
      assert_includes response.body, "Advanced details"
      assert_includes response.body, "stack line 1"
      assert_includes response.body, "Overview"
      assert_match(/<dt>Finished<\/dt>\s*<dd><time[^>]*>\d{2}\.\d{2}\.\d{4} \d{2}:\d{2}:\d{2}/, response.body)
    end
  end

  test "workflow run detail preserves full long single-line errors" do
    long_error = "API error: " + ("x" * 220)
    failed_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: [@trigger],
      created_at: 5.minutes.ago,
      updated_at: 30.seconds.ago,
    )
    DashboardJobRows.fail_job!(job_id: failed_job.id, error: long_error, created_at: 30.seconds.ago)

    get "/workflow-runs/#{failed_job.id}"

    assert_response :success
    assert_includes response.body, "Failure summary"
    assert_includes response.body, "Full error"
    assert_includes response.body, long_error
  end

  test "workflow run detail hides failure details when run succeeded" do
    get "/workflow-runs/#{@job.id}"

    assert_response :success
    assert_not_includes response.body, "Failure summary"
    assert_not_includes response.body, "Full error"
  end

  test "workflow run detail shows absolute metadata timestamps" do
    get "/workflow-runs/#{@job.id}"

    assert_response :success
    assert_includes response.body, "Summary"
    assert_includes response.body, "Duration"
    assert_match(/<span class="label">Duration<\/span>\s*<strong>\d{2}:\d{2}:\d{2}<\/strong>/, response.body)
    assert_not_includes response.body, "<span class=\"label\">Result</span>"
    assert_match(/<dt>Enqueued<\/dt>\s*<dd><time[^>]*>\d{2}\.\d{2}\.\d{4} \d{2}:\d{2}:\d{2}/, response.body)
    assert_no_match(/<dt>Enqueued<\/dt>\s*<dd><time[^>]*>about /, response.body)
    assert_match(/<dt>Finished<\/dt>\s*<dd><time[^>]*>\d{2}\.\d{2}\.\d{4} \d{2}:\d{2}:\d{2}/, response.body)
    assert_not_includes response.body, "Recorded"
  end

  test "workflow run detail hides finished timestamp for non-terminal runs" do
    queued_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: [@trigger],
      created_at: 30.seconds.ago,
      updated_at: 30.seconds.ago,
    )

    get "/workflow-runs/#{queued_job.id}"

    assert_response :success
    assert_no_match(/<dt>Finished<\/dt>/, response.body)
  end

  test "workflow run detail shows scheduled timestamp only in advanced details" do
    scheduled_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: [@trigger],
      created_at: Time.zone.parse("2026-04-23 10:00:00 UTC"),
      updated_at: Time.zone.parse("2026-04-23 10:05:15 UTC"),
      finished_at: Time.zone.parse("2026-04-23 10:05:15 UTC"),
      scheduled_at: Time.zone.parse("2026-04-23 10:00:00 UTC"),
    )

    get "/workflow-runs/#{scheduled_job.id}"

    assert_response :success
    assert_no_match(/<span class="label">Scheduled<\/span>/, response.body)
    assert_match(/<dt>Scheduled<\/dt>\s*<dd><time[^>]*>\d{2}\.\d{2}\.\d{4} \d{2}:\d{2}:\d{2}/, response.body)
  end

  test "successful workflow run detail does not show rerun action" do
    get "/workflow-runs/#{@job.id}"

    assert_response :success
    assert_not_includes response.body, "Rerun"
    assert_not_includes response.body, "/workflow-runs/#{@job.id}/rerun"
  end

  test "only a failed workflow run can be rerun and only by POST" do
    failed_job = create_dashboard_workflow(workflow_key: "failed_workflow", trigger_key: @trigger, run_status: "failed", recorded_at: Time.current)
    running_job = DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [@trigger])
    claim_job!(running_job)

    assert_no_difference -> { Dashboard::EnqueueRequest.count } do
      [@job.id, running_job.id, SecureRandom.uuid].each do |id|
        post "/workflow-runs/#{id}/rerun"

        assert_response :not_found
      end

      get "/workflow-runs/#{failed_job.id}/rerun"

      assert_response :not_found
    end
  end

  test "rerun starts a new workflow through the worker with its original inputs" do
    workflow = Workflows::AdmissionWorkflow
    previous_adapter = workflow.queue_adapter
    workflow.queue_adapter = :good_job
    payload = { "partition" => "original", "date" => Date.new(2026, 4, 23) }.with_indifferent_access
    original_input = ["manual:manual", { trigger_payload: payload }]
    failed = DashboardJobRows.create_job!(job_class_name: workflow.name, arguments: original_input, queue_name: "replay", priority: 2,
      created_at: 5.minutes.ago)
    failed.executions.create!(job_class: workflow.name, queue_name: "replay", serialized_params: failed.serialized_params,
      created_at: 4.minutes.ago, finished_at: 3.minutes.ago)
    retry_params = failed.serialized_params.merge("arguments" => ["manual:retry"], "queue_name" => "retry", "priority" => 5, "resumptions" => 1)
    failed.executions.create!(job_class: workflow.name, queue_name: "retry", serialized_params: retry_params,
      created_at: 2.minutes.ago, finished_at: 30.seconds.ago)
    failed.update!(serialized_params: retry_params, queue_name: "retry", priority: 5, error: "boom", finished_at: 30.seconds.ago)

    get "/workflow-runs/#{failed.id}"

    assert_select "code[title=?]", original_input.first
    assert_select "form[action=?][method=post] button", "/workflow-runs/#{failed.id}/rerun", text: /Rerun from start/

    assert_difference -> { Dashboard::EnqueueRequest.for_workflow([workflow.name]).count }, 1 do
      post "/workflow-runs/#{failed.id}/rerun", params: { trigger_key: "manual:retry" }
    end

    request = Dashboard::EnqueueRequest.for_workflow([workflow.name]).sole

    assert_response :see_other
    assert_redirected_to "/workflows/admission_workflow/run-requests/#{request.id}"
    assert_not_equal failed.id, request.workflow_job_id

    follow_redirect!

    assert_includes response.body, "Waiting for worker"
    GoodJob::Job.find(request.id).perform(lock_id: nil)
    new_run = request.workflow_run

    restored = ActiveJob::Arguments.deserialize(new_run.serialized_params.fetch("arguments"))

    assert_equal original_input, restored
    assert_equal "original", restored.last.fetch(:trigger_payload)[:partition]
    assert_equal "replay", new_run.queue_name
    assert_equal 2, new_run.priority
    assert_equal 0, new_run.resumptions
    assert_equal "failed", Dashboard::Run.find(failed.id).status

    get "/workflows/admission_workflow/run-requests/#{request.id}"

    assert_redirected_to "/workflow-runs/#{new_run.id}"
  ensure
    workflow.queue_adapter = previous_adapter
  end

  test "rerun resolves pack constants only on the worker" do
    workflow = Workflows::AdmissionWorkflow
    previous_adapter = workflow.queue_adapter
    workflow.queue_adapter = :good_job
    pack_type = Class.new
    failed = stub_const(Workflows, :ReportType, pack_type, exists: false) do
      DashboardJobRows.create_job!(job_class_name: workflow.name, error: "boom", finished_at: Time.current,
        arguments: ["manual:manual", { trigger_payload: { "type" => pack_type } }])
    end

    post "/workflow-runs/#{failed.id}/rerun"

    assert_response :see_other
    request = Dashboard::EnqueueRequest.for_workflow([workflow.name]).sole
    stub_const(Workflows, :ReportType, pack_type, exists: false) do
      GoodJob::Job.find(request.id).perform(lock_id: nil)

      restored = ActiveJob::Arguments.deserialize(request.workflow_run.serialized_params.fetch("arguments"))

      assert_same pack_type, restored.last.dig(:trigger_payload, "type")
    end
  ensure
    workflow.queue_adapter = previous_adapter
  end

  test "workflow run detail renders compact log messages without repeated correlation tags" do
    with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") do
      stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
        .to_return(
          status: 200,
          body: {
            "_time"                     => "2026-04-15T12:00:01Z",
            "_msg"                      => MultiJSON.generate(
              "level"   => "info",
              "message" => "[r3x.run_active_job_id=#{@job.active_job_id}] [r3x.workflow_key=test_workflow] [r3x.trigger_key=#{@trigger}] [#{WORKFLOW_JOB_CLASS_NAME}] Running workflow trigger_type=schedule",
            ),
            "kubernetes.container_name" => "app",
            "kubernetes.pod_name"       => "r3x-jobs-123",
          }.to_json + "\n",
        )

      get "/workflow-runs/#{@job.id}"

      assert_response :success
      assert_select "#run-logs .log-entry" do
        assert_select ".log-message", text: "Running workflow trigger_type=schedule"
        assert_select ".log-time", text: "12:00:01"
        assert_select ".log-level", text: "INFO"
      end
      assert_not_includes response.body, "log-meta"
      assert_not_includes response.body, "r3x-jobs-123 / app"
      assert_not_includes response.body, "[r3x.run_active_job_id="
      assert_not_includes response.body, "[r3x.workflow_key=test_workflow]"
      assert_not_includes response.body, "[#{WORKFLOW_JOB_CLASS_NAME}]"
    end
  end

  test "workflow run detail renders logs immediately when configured" do
    with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") do
      stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
        .to_return(status: 200, body: "")

      get "/workflow-runs/#{@job.id}"

      assert_response :success
      assert_includes response.body, "Logs"
      assert_includes response.body, "No indexed logs were found for this run in its execution window."
      assert_not_includes response.body, "Hide logs"
      assert_not_includes response.body, "Load logs"
      assert_select "section.logs-placeholder-panel", count: 0
    end
  end

  [150, 151, 200].each do |record_count|
    test "workflow run log panels show the latest entries and truncation for #{record_count} records" do
      entries = record_count.downto(1).map do |number|
        {
          "_time" => (@job.created_at + number.seconds).iso8601,
          "_msg"  => number == record_count ? "Final failure" : "Entry #{number}",
          "level" => number == record_count ? "error" : "info",
        }
      end

      stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
        .with(body: hash_including("query" => /\| sort by \(_time desc\) limit 151\z/, "limit" => "151"))
        .to_return(status: 200, body: entries.first(151).map(&:to_json).join("\n"))

      ["/workflow-runs/#{@job.id}", "/workflow-runs/#{@job.id}/logs"].each do |path|
        with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") { get path }

        assert_response :success
        assert_select ".log-entry", count: 150
        assert_equal "Entry #{record_count - 149}", css_select(".log-message").first.text
        assert_equal "Final failure", css_select(".log-message").last.text
        assert_select ".log-entry-error .log-message", text: "Final failure"
        assert_select ".log-tail-notice", count: record_count > 150 ? 1 : 0
      end
    end
  end

  [1, 151].each do |record_count|
    test "workflow run logs report when all #{record_count} returned records are malformed" do
      entry = { "_time" => (@job.created_at + 1.second).iso8601, "level" => "trace", "_msg" => "Malformed entry" }
      body = Array.new(record_count, entry.to_json).join("\n")

      stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
        .to_return(status: 200, body:)

      with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") { get "/workflow-runs/#{@job.id}/logs" }

      assert_response :success
      assert_select ".log-entry", count: 0
      assert_select ".log-tail-notice", count: record_count > 150 ? 1 : 0
      assert_includes response.body, "No displayable log entries were found in the latest log window."
      assert_not_includes response.body, "No indexed logs were found"
    end
  end

  test "running workflow run logs show waiting state before first line arrives" do
    with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") do
      running_job = DashboardJobRows.create_job!(
        job_class_name: WORKFLOW_JOB_CLASS_NAME,
        arguments: [@trigger],
        active_job_id: "747dfd5c-f285-5981-ae99-a6771137ef67",
        created_at: 1.minute.ago,
        updated_at: 30.seconds.ago,
      )
      claim_job!(running_job)

      stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
        .to_return(status: 200, body: "")

      get "/workflow-runs/#{running_job.id}"

      assert_response :success
      assert_includes response.body, "Waiting for first log line..."
      assert_includes response.body, "Last updated --:--:--"
    end
  end

  test "queued workflow run logs auto-refresh while waiting" do
    with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") do
      queued_job = DashboardJobRows.create_job!(
        job_class_name: WORKFLOW_JOB_CLASS_NAME,
        arguments: [@trigger],
        active_job_id: "caf93501-0516-56d6-a5b8-cd5903dae519",
        created_at: 1.minute.ago,
        updated_at: 30.seconds.ago,
      )

      stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
        .to_return(status: 200, body: "")

      get "/workflow-runs/#{queued_job.id}"

      assert_response :success
      assert_includes response.body, 'data-r3x-log-refresh="true"'
      assert_includes response.body, "data-r3x-log-refresh-select"
      assert_includes response.body, "data-r3x-log-live-indicator"
      assert_includes response.body, "Live"
      assert_includes response.body, 'value="30s" selected="selected"'
      assert_includes response.body, "data-r3x-log-last-updated"
      assert_includes response.body, "Waiting for first log line..."
      assert_includes response.body, "/workflow-runs/#{queued_job.id}/logs"
    end
  end

  test "running workflow run logs auto-refresh while visible" do
    with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") do
      running_job = DashboardJobRows.create_job!(
        job_class_name: WORKFLOW_JOB_CLASS_NAME,
        arguments: [@trigger],
        active_job_id: "1c89662d-08c6-5361-ba13-fd57b9bb11c6",
        created_at: 1.minute.ago,
        updated_at: 30.seconds.ago,
      )
      claim_job!(running_job)

      stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
        .to_return(
          status: 200,
          body: {
            "_time" => "2026-04-15T12:00:01Z",
            "_msg"  => MultiJSON.generate("level" => "info", "message" => "[r3x.run_active_job_id=1c89662d-08c6-5361-ba13-fd57b9bb11c6] Still working"),
          }.to_json + "\n",
        )

      get "/workflow-runs/#{running_job.id}"

      assert_response :success
      assert_includes response.body, 'data-r3x-log-refresh="true"'
      assert_includes response.body, "data-r3x-log-refresh-select"
      assert_includes response.body, "data-r3x-log-live-indicator"
      assert_includes response.body, "Live"
      assert_includes response.body, 'value="30s" selected="selected"'
      assert_includes response.body, "data-r3x-log-last-updated"
      assert_includes response.body, "12:00:01"
      assert_includes response.body, "/workflow-runs/#{running_job.id}/logs"
      assert_includes response.body, "Still working"
    end
  end

  %w[sleeping scheduled blocked].each do |status|
    test "#{status} workflow run logs remain refreshable" do
      with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") do
        stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query").to_return(status: 200, body: "")

        job = DashboardJobRows.create_job!(
          job_class_name: WORKFLOW_JOB_CLASS_NAME,
          arguments: [@trigger],
          concurrency_key: "test-key",
          created_at: 1.minute.ago,
          scheduled_at: 1.hour.from_now,
        )

        DashboardJobRows.block_job!(job_id: job.id) if status == "blocked"
        job.update!(serialized_params: job.serialized_params.merge("resumptions" => 1)) if status == "sleeping"

        get "/workflow-runs/#{job.id}/logs"

        assert_response :success
        assert_select "#run-logs[data-r3x-run-status=?][data-r3x-log-refresh=?]", status, "true"
        assert_select "select[data-r3x-log-refresh-select]", count: 1
        assert_includes response.body, "/workflow-runs/#{job.id}/logs"
      end
    end
  end

  test "terminal workflow run logs do not auto-refresh" do
    with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") do
      stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
        .to_return(status: 200, body: "")

      get "/workflow-runs/#{@job.id}"

      assert_response :success
      assert_includes response.body, 'data-r3x-log-refresh="false"'
      assert_select "select[data-r3x-log-refresh-select]", count: 0
      assert_select "[data-r3x-log-refresh-status]", count: 0
    end
  end

  test "workflow run logs endpoint renders only refreshable panel" do
    with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") do
      running_job = DashboardJobRows.create_job!(
        job_class_name: WORKFLOW_JOB_CLASS_NAME,
        arguments: [@trigger],
        active_job_id: "a8a515cd-097c-429a-a683-b02d2821ff42",
        created_at: 1.minute.ago,
        updated_at: 30.seconds.ago,
      )
      claim_job!(running_job)

      stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
        .to_return(
          status: 200,
          body: {
            "_time" => "2026-04-15T12:00:02Z",
            "_msg"  => MultiJSON.generate("level" => "info", "message" => "[r3x.run_active_job_id=a8a515cd-097c-429a-a683-b02d2821ff42] Fresh line"),
          }.to_json + "\n",
        )

      get "/workflow-runs/#{running_job.id}/logs"

      assert_response :success
      assert_includes response.body, 'id="run-logs"'
      assert_includes response.body, 'data-r3x-log-refresh="true"'
      assert_includes response.body, "Fresh line"
      assert_not_includes response.body, "<html"
      assert_not_includes response.body, "R3x Dashboard"
    end
  end

  test "recent runs keeps run detail shortcut when logs are configured" do
    with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") do
      get "/workflow-runs"

      assert_response :success
      assert_includes response.body, "Open run"
      assert_not_includes response.body, "logs=1"
    end
  end

  test "recent runs hides log shortcut when provider-specific config is missing" do
    with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => nil) do
      get "/workflow-runs"

      assert_response :success
      assert_not_includes response.body, "View logs"
    end
  end

  test "workflow run detail reports unsupported log provider" do
    with_env("R3X_LOGS_PROVIDER" => "unknown") do
      get "/workflow-runs/#{@job.id}", params: { logs: 1 }

      assert_response :success
      assert_includes response.body, "Log query failed: Unsupported logs provider: unknown"
    end
  end

  test "workflow detail does not show logs shortcut" do
    with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") do
      get "/workflows/test_workflow"

      assert_response :success
      assert_not_includes response.body, "Load logs"
      assert_not_includes response.body, "Hide logs"
      assert_not_includes response.body, "Recent logs"
    end
  end

  test "workflow detail recent runs lead with trigger and omit workflow queue columns" do
    get "/workflows/test_workflow"

    assert_response :success
    recent_runs = css_select("section").find { |section| section.at_css("h3")&.text == "Recent runs" }

    assert_equal %w[Result Observed Trigger Open], recent_runs.css("thead th").map(&:text)
    assert_not_includes response.body, "<th>Workflow</th>"
    assert_not_includes response.body, "<th>Queue</th>"
  end

  test "recent runs table omits queue and inline job label" do
    get "/workflow-runs"

    assert_response :success
    assert_equal %w[Workflow Result Observed Trigger Open], css_select("table").last.css("thead th").map(&:text)
    assert_not_includes response.body, "<th>Queue</th>"
    assert_not_includes response.body, WORKFLOW_JOB_CLASS_NAME
  end

  test "ops jobs route is no longer exposed" do
    get "/ops/jobs"

    assert_response :not_found
  end

  test "workflow detail can queue and display a run request from recurring task" do
    assert_difference -> { GoodJob::Job.where(job_class: "R3x::Workflow::EnqueueJob").count }, 1 do
      post "/workflows/test_workflow/runs"
    end

    job = GoodJob::Job.where(job_class: R3x::Workflow::EnqueueJob.name).sole

    assert_redirected_to "/workflows/test_workflow/run-requests/#{job.id}"
    assert_equal [], Dashboard::EnqueueRequest.find(job.id).workflow_arguments.second

    follow_redirect!

    assert_response :success
    assert_includes response.body, "Waiting for worker"
    assert_select "[data-r3x-run-tracking-url]"
  end

  test "run now redirects to the saved request when immediate lookup is unavailable" do
    Dashboard::EnqueueRequest.stubs(:find).raises(ActiveRecord::ConnectionNotEstablished, "request lookup unavailable")
    requests = GoodJob::Job.where(job_class: R3x::Workflow::EnqueueJob.name)

    assert_difference -> { requests.count }, 1 do
      post "/workflows/test_workflow/runs"
    end

    assert_response :see_other
    assert_redirected_to "/workflows/test_workflow/run-requests/#{requests.sole.id}"
  end

  test "workflow index shows run now for manual-only workflows discovered from direct runs" do
    clear_tables
    DashboardJobRows.create_job!(
      job_class_name: "Workflows::ManualOnlyWorkflow",
      arguments: [],
      finished_at: 1.minute.ago,
      created_at: 2.minutes.ago,
      updated_at: 1.minute.ago,
    )

    get "/workflows"

    assert_response :success
    assert_includes response.body, "Manual Only Workflow"
    assert_includes response.body, "/workflows/manual_only_workflow/runs"
    assert_not_includes response.body, "Unavailable"
  end

  test "a due continuation leaves the newer failure and its Run now queue in place" do
    clear_tables
    class_name = "Workflows::ManualOnlyWorkflow"
    waiting = DashboardJobRows.create_job!(
      job_class_name: class_name, arguments: [], queue_name: "batch", priority: 9, scheduled_at: 2.minutes.from_now,
    )
    waiting.update!(serialized_params: waiting.serialized_params.merge("continuation" => { "completed" => ["read"] }))
    travel 1.minute
    failed = DashboardJobRows.create_job!(
      job_class_name: class_name, arguments: [], queue_name: "fast", priority: 1, finished_at: Time.current, error: "broken",
    )
    travel 2.minutes

    get "/"

    assert_select "#needs-attention a[href=?]", "/workflow-runs/#{failed.id}"
    assert_select ".overview-recent-runs-table tbody tr:first-child a[href=?]", "/workflow-runs/#{failed.id}"

    post "/workflows/manual_only_workflow/runs"

    assert_response :see_other
    request = Dashboard::EnqueueRequest.admissions.sole

    assert_equal "fast", request.queue_name
    assert_equal 1, request.priority
  end

  test "run request follows only its reserved workflow even before admission finishes" do
    request = Dashboard::EnqueueRequest.find(enqueue_request)
    claim_job!(request)
    get "/workflows/test_workflow/run-requests/#{request.id}"

    assert_select '[data-r3x-run-status="running"][data-r3x-run-tracking-url]'
    assert_select "h3", text: "Worker is starting your run"

    target = DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], active_job_id: request.workflow_job_id, finished_at: Time.current)
    DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], active_job_id: "04410f19-12a8-58ef-9b53-a78d1db70a14")

    get "/workflows/test_workflow/run-requests/#{request.id}.json"

    assert_response :success
    assert_equal "/workflow-runs/#{target.id}", response.parsed_body.fetch("run_url")

    DashboardJobRows.fail_job!(job_id: request.id, error: "worker stopped")
    get "/workflows/test_workflow/run-requests/#{request.id}"

    assert_redirected_to "/workflow-runs/#{target.id}"
    follow_redirect!

    assert_includes response.body, "Completed"
  end

  test "a saved request stays readable when GoodJob expires the last manual run" do
    clear_tables
    DashboardJobRows.create_job!(
      job_class_name: "Workflows::ManualOnlyWorkflow",
      arguments: [],
      finished_at: 20.days.ago,
      created_at: 21.days.ago,
      updated_at: 20.days.ago,
    )
    post "/workflows/manual_only_workflow/runs"

    assert_response :see_other

    url = response.location
    request = Dashboard::EnqueueRequest.for_workflow(["Workflows::ManualOnlyWorkflow"]).sole

    GoodJob.cleanup_preserved_jobs

    assert_empty Dashboard::Run.direct_workflows

    get url

    assert_response :success
    assert_includes response.body, "Waiting for worker"
    assert_select 'a[href="/workflows/manual_only_workflow"]', count: 0

    DashboardJobRows.fail_job!(job_id: request.id, error: { "exception_class" => "NameError", "message" => "Missing workflow" })
    get "#{url}.json"

    assert_response :success
    assert_equal({ "status" => "failed" }, response.parsed_body)

    get url

    assert_includes response.body, "Missing workflow"

    get "/workflows"

    assert_not_includes response.body, "/workflows/manual_only_workflow/runs"
  end

  test "run request polling waits for admission without requiring logs" do
    request_id = enqueue_request

    get "/workflows/test_workflow/run-requests/#{request_id}.json"

    assert_response :success
    assert_equal({ "status" => "queued" }, response.parsed_body)
  end

  test "failed run requests show their error without claiming the workflow succeeded" do
    request_id = enqueue_request
    DashboardJobRows.fail_job!(job_id: request_id, error: { "exception_class" => "NameError", "message" => "Workflow is not loaded" })

    get "/workflows/test_workflow/run-requests/#{request_id}"

    assert_response :success
    assert_includes response.body, "Run request failed"
    assert_includes response.body, "Workflow is not loaded"
    assert_select "[data-r3x-run-tracking-url]", count: 0
  end

  test "a finished request whose run was removed does not wait forever or choose another run" do
    request = Dashboard::EnqueueRequest.find(enqueue_request)
    request.update!(finished_at: Time.current)

    get "/workflows/test_workflow/run-requests/#{request.id}"

    assert_response :success
    assert_includes response.body, "Run unavailable"
    assert_select "[data-r3x-run-tracking-url]", count: 0
  end

  test "run request lookup excludes ordinary jobs and requests for other workflows" do
    request_id = enqueue_request(class_name: "Workflows::OtherWorkflow")

    [request_id, @job.id].each do |id|
      get "/workflows/test_workflow/run-requests/#{id}"

      assert_response :not_found
    end
  end

  test "run status polling does not fetch optional logs" do
    with_env("R3X_LOGS_PROVIDER" => "victorialogs", "R3X_VICTORIA_LOGS_URL" => "http://victoria-logs.test:9428") do
      R3x::Dashboard::Logs.expects(:run_logs).never

      get "/workflow-runs/#{@job.id}.json"

      assert_response :success
      assert_equal({ "status" => "finished", "resumptions" => 0 }, response.parsed_body)
    end
  end

  test "successive waits keep the same GoodJob run URL from the first checkpoint" do
    workflow = Workflows::ContinuableWorkflow
    previous_adapter = workflow.queue_adapter
    workflow.queue_adapter = :good_job
    id = workflow.perform_later.job_id

    2.times do |resumptions|
      job = GoodJob::Job.find(id)
      travel_to(job.scheduled_at) { job.perform(lock_id: nil) }
      get "/workflow-runs/#{id}.json"

      assert_equal({ "status" => "sleeping", "resumptions" => resumptions }, response.parsed_body)
      assert_equal [id], Dashboard::Run.for_status("sleeping").ids

      get "/workflow-runs/#{id}"

      assert_select "[data-r3x-run-tracking-url=?][data-r3x-resumptions=?]", "/workflow-runs/#{id}.json", resumptions.to_s
      assert_select ".run-heading", text: /resumptions: 1/ if resumptions == 1
    end
  ensure
    workflow.queue_adapter = previous_adapter
    workflow.reset_events!
  end

  test "unfinished runs track status without a logs provider" do
    with_env("R3X_LOGS_PROVIDER" => nil, "R3X_VICTORIA_LOGS_URL" => nil) do
      @job.update!(finished_at: nil)

      get "/workflow-runs/#{@job.id}"

      assert_response :success
      assert_select "[data-r3x-run-tracking-url=?]", "/workflow-runs/#{@job.id}.json"
    end
  end

  test "workflow detail displays failed admission errors and distinguishes admitted requests from run results" do
    failed_request_id = enqueue_request
    DashboardJobRows.fail_job!(job_id: failed_request_id, error: { "exception_class" => "NameError", "message" => "Workflow is not loaded" })
    admitted_request = Dashboard::EnqueueRequest.find(enqueue_request)
    admitted_request.update!(finished_at: Time.current)

    get "/workflows/test_workflow"

    assert_response :success
    assert_includes response.body, "Workflow is not loaded"
    assert_includes response.body, "Admitted"
    assert_includes response.body, "check Recent runs for the workflow result"
    assert_select "a[href=?]", "/workflows/test_workflow/run-requests/#{failed_request_id}", text: failed_request_id
    assert_select "a[href=?]", "/workflows/test_workflow/run-requests/#{admitted_request.id}", text: admitted_request.id
    assert_equal [@job.id], R3x::Dashboard::Workflow::Runs.new(workflow_key: "test_workflow").all.map { |run| run[:job_id] }
  end

  test "workflow detail run now returns not found for unknown workflow keys" do
    clear_tables

    post "/workflows/missing_workflow/runs"

    assert_response :not_found
  end

  test "workflow detail run now shows a safe message when enqueue fails" do
    GoodJob::Job.stubs(:enqueue).raises(ActiveRecord::StatementInvalid, "queue storage unavailable")

    assert_no_difference -> { GoodJob::Job.count } do
      post "/workflows/test_workflow/runs"
    end

    assert_response :internal_server_error
    assert_select "[role=alert]", text: /Could not confirm the run request\. Check Run requests and Recent runs/
    assert_not_includes response.body, "queue storage unavailable"
  end

  private

  def enqueue_request(class_name: WORKFLOW_JOB_CLASS_NAME)
    Dashboard::DirectWorkflowEnqueuer.enqueue!(class_name:, arguments: [], queue_name: "default", priority: 0)
  end

  def clear_tables
    @dashboard_cron&.clear
    TestDbCleanup.clear_runtime_tables!
  end

  def claim_job!(job)
    job.update!(DashboardJobRows.running_at(30.seconds.ago))
  end

  def create_dashboard_workflow(workflow_key:, trigger_key:, run_status: nil, recorded_at: nil)
    job_class_name = DashboardTestWorkflows.ensure_class(workflow_key.camelize)

    stub_schedule(
      key: "workflow:#{workflow_key}:#{trigger_key}",
      schedule: "0 * * * *",
      class_name: job_class_name,
      queue_name: "default",
    )

    return if run_status.blank?

    job = DashboardJobRows.create_job!(
      job_class_name:,
      arguments: [trigger_key],
      finished_at: (run_status == "finished") ? recorded_at : nil,
      created_at: recorded_at - 1.minute,
      updated_at: recorded_at,
    )

    return job unless run_status == "failed"

    DashboardJobRows.fail_job!(job_id: job.id, error: "#{workflow_key} failed", created_at: recorded_at)
    job
  end
end
