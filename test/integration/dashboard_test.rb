# frozen_string_literal: true

require "test_helper"
require_relative "../fixtures/workflows/admission_workflow/workflow"

class DashboardTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  WORKFLOW_JOB_CLASS_NAME = DashboardTestWorkflows.ensure_class("TestWorkflow").freeze

  setup do
    clear_tables
    clear_enqueued_jobs
    @trigger = "schedule:abc123".freeze
    SolidQueue::RecurringTask.create!(
      key: "workflow:test_workflow:#{@trigger}",
      schedule: "0 * * * *",
      class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: [@trigger],
      queue_name: "default",
      static: false,
    )
    @job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: [@trigger],
      active_job_id: "aj-123",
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
    15.times do |index|
      DashboardJobRows.create_job!(
        job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [@trigger], active_job_id: "resumed-overview",
        created_at: (30 - index).seconds.ago, finished_at: (29 - index).seconds.ago
      )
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
    SolidQueue::FailedExecution.create!(job_id: failed_job.id, error: "boom", created_at: 30.seconds.ago)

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

  test "root overview formats structured failure details instead of dumping raw hash text" do
    failed_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: [@trigger],
      created_at: 5.minutes.ago,
      updated_at: 30.seconds.ago,
    )
    SolidQueue::FailedExecution.create!(
      job_id: failed_job.id,
      error: '{"exception_class" => "HTTPX::HTTPError", "message" => "the server responded with status 403", "backtrace" => ["line one", "line two"]}',
      created_at: 30.seconds.ago,
    )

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
      assert_includes response.body, "Last run"
      assert_includes response.body, "Last seen"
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
    SolidQueue::FailedExecution.create!(job_id: failed_job.id, error: "boom", created_at: 30.seconds.ago)

    get "/workflows/test_workflow"

    assert_response :success
    assert_includes response.body, "Latest failure"
    assert_includes response.body, "/workflow-runs/#{failed_job.id}"
  end

  test "workflows index links last run to run details when the latest run failed" do
    failed_job = DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_JOB_CLASS_NAME,
      arguments: [@trigger],
      created_at: 5.minutes.ago,
      updated_at: 30.seconds.ago,
    )
    SolidQueue::FailedExecution.create!(job_id: failed_job.id, error: "boom", created_at: 30.seconds.ago)

    get "/workflows"

    assert_response :success
    assert_includes response.body, "Failed"
    assert_includes response.body, 'title="boom"'
    assert_includes response.body, "/workflow-runs/#{failed_job.id}"
  end

  test "workflows index renders sortable headers with anchored links" do
    get "/workflows"

    assert_response :success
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
        active_job_id: "aj-running-#{index}",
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
    SolidQueue::FailedExecution.create!(job_id: failed_job.id, error: "boom", created_at: 30.seconds.ago)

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
      SolidQueue::FailedExecution.create!(job_id: failed_job.id, error: "boom\nstack line 1\nstack line 2", created_at: 30.seconds.ago)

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
    SolidQueue::FailedExecution.create!(job_id: failed_job.id, error: long_error, created_at: 30.seconds.ago)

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
      [@job.id, running_job.id, 0].each do |id|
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
    workflow.queue_adapter = :solid_queue
    original_input = ["manual:manual", { trigger_payload: { "partition" => "original", "date" => Date.new(2026, 4, 23) } }]
    workflow_job_id = SecureRandom.uuid
    original = DashboardJobRows.create_job!(job_class_name: workflow.name, arguments: original_input, queue_name: "replay", priority: 2,
      active_job_id: workflow_job_id, created_at: 5.minutes.ago, finished_at: 4.minutes.ago)
    failed = DashboardJobRows.create_job!(job_class_name: workflow.name, arguments: ["manual:retry"],
      active_job_id: workflow_job_id, created_at: 3.minutes.ago)
    SolidQueue::FailedExecution.create!(job_id: failed.id, error: "boom", created_at: 30.seconds.ago)

    get "/workflow-runs/#{failed.id}"

    assert_select "form[action=?][method=post] button", "/workflow-runs/#{failed.id}/rerun", text: /Rerun from start/

    assert_difference -> { Dashboard::EnqueueRequest.for_workflow([workflow.name]).count }, 1 do
      post "/workflow-runs/#{failed.id}/rerun", params: { trigger_key: "manual:retry" }
    end

    request = Dashboard::EnqueueRequest.for_workflow([workflow.name]).sole

    assert_response :see_other
    assert_redirected_to "/workflows/admission_workflow/run-requests/#{request.id}"
    assert_not_equal workflow_job_id, request.workflow_job_id

    follow_redirect!

    assert_includes response.body, "Waiting for worker"
    ActiveJob::Base.execute(request.arguments)
    new_run = request.workflow_run

    assert_equal original_input, ActiveJob::Arguments.deserialize(new_run.arguments.fetch("arguments"))
    assert_equal "replay", new_run.queue_name
    assert_equal 2, new_run.priority
    assert_equal 0, new_run.resumptions
    assert_predicate original.reload, :finished_at?
    assert_equal "failed", Dashboard::Run.find(failed.id).status

    get "/workflows/admission_workflow/run-requests/#{request.id}"

    assert_redirected_to "/workflow-runs/#{new_run.id}"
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
        active_job_id: "aj-running-empty",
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
        active_job_id: "aj-queued",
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
        active_job_id: "aj-running",
        created_at: 1.minute.ago,
        updated_at: 30.seconds.ago,
      )
      claim_job!(running_job)

      stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
        .to_return(
          status: 200,
          body: {
            "_time" => "2026-04-15T12:00:01Z",
            "_msg"  => MultiJSON.generate("level" => "info", "message" => "[r3x.run_active_job_id=aj-running] Still working"),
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
          active_job_id: "aj-#{status}",
          concurrency_key: "test-key",
          created_at: 1.minute.ago,
          scheduled_at: 1.hour.from_now,
        )
        SolidQueue::ReadyExecution.where(job_id: job.id).delete_all

        if status == "blocked"
          SolidQueue::ScheduledExecution.where(job_id: job.id).delete_all
          SolidQueue::BlockedExecution.create!(
            job_id: job.id,
            queue_name: job.queue_name,
            priority: job.priority,
            concurrency_key: "test-key",
            expires_at: 1.hour.from_now,
          )
        else
          job.update!(arguments: job.arguments.merge("resumptions" => 1)) if status == "sleeping"
          SolidQueue::ScheduledExecution.find_or_initialize_by(job_id: job.id).update!(
            queue_name: job.queue_name, priority: job.priority, scheduled_at: job.scheduled_at,
          )
        end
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
        active_job_id: "aj-running-panel",
        created_at: 1.minute.ago,
        updated_at: 30.seconds.ago,
      )
      claim_job!(running_job)

      stub_request(:post, "http://victoria-logs.test:9428/select/logsql/query")
        .to_return(
          status: 200,
          body: {
            "_time" => "2026-04-15T12:00:02Z",
            "_msg"  => MultiJSON.generate("level" => "info", "message" => "[r3x.run_active_job_id=aj-running-panel] Fresh line"),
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
    assert_difference -> { SolidQueue::Job.where(class_name: "R3x::Workflow::EnqueueJob").count }, 1 do
      post "/workflows/test_workflow/runs"
    end

    job = SolidQueue::Job.order(:id).last

    assert_redirected_to "/workflows/test_workflow/run-requests/#{job.id}"
    assert_equal [], Dashboard::EnqueueRequest.find(job.id).workflow_arguments.second

    follow_redirect!

    assert_response :success
    assert_includes response.body, "Waiting for worker"
    assert_select "[data-r3x-run-tracking-url]"
  end

  test "run now redirects to the saved request when immediate lookup is unavailable" do
    Dashboard::EnqueueRequest.stubs(:find).raises(ActiveRecord::ConnectionNotEstablished, "request lookup unavailable")
    requests = SolidQueue::Job.where(class_name: R3x::Workflow::EnqueueJob.name)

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

  test "run request follows only its reserved workflow even before admission finishes" do
    request = Dashboard::EnqueueRequest.find(enqueue_request)
    target = DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], active_job_id: request.workflow_job_id, finished_at: Time.current)
    DashboardJobRows.create_job!(job_class_name: WORKFLOW_JOB_CLASS_NAME, arguments: [], active_job_id: "another-run")

    get "/workflows/test_workflow/run-requests/#{request.id}.json"

    assert_response :success
    assert_equal "/workflow-runs/#{target.id}", response.parsed_body.fetch("run_url")

    get "/workflows/test_workflow/run-requests/#{request.id}"

    assert_redirected_to "/workflow-runs/#{target.id}"
    follow_redirect!

    assert_includes response.body, "Completed"
  end

  test "run request polling waits for admission without requiring logs" do
    request_id = enqueue_request

    get "/workflows/test_workflow/run-requests/#{request_id}.json"

    assert_response :success
    assert_equal({ "status" => "queued" }, response.parsed_body)
  end

  test "failed run requests show their error without claiming the workflow succeeded" do
    request_id = enqueue_request
    SolidQueue::ReadyExecution.where(job_id: request_id).delete_all
    SolidQueue::FailedExecution.create!(job_id: request_id, error: { "exception_class" => "NameError", "message" => "Workflow is not loaded" })

    get "/workflows/test_workflow/run-requests/#{request_id}"

    assert_response :success
    assert_includes response.body, "Run request failed"
    assert_includes response.body, "Workflow is not loaded"
    assert_select "[data-r3x-run-tracking-url]", count: 0
  end

  test "a finished request whose run was removed does not wait forever or choose another run" do
    request = Dashboard::EnqueueRequest.find(enqueue_request)
    SolidQueue::ReadyExecution.where(job_id: request.id).delete_all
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
      assert_equal({ "status" => "finished" }, response.parsed_body)
    end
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
    SolidQueue::ReadyExecution.where(job_id: failed_request_id).delete_all
    SolidQueue::FailedExecution.create!(job_id: failed_request_id, error: { "exception_class" => "NameError", "message" => "Workflow is not loaded" })
    admitted_request = Dashboard::EnqueueRequest.find(enqueue_request)
    SolidQueue::ReadyExecution.where(job_id: admitted_request.id).delete_all
    admitted_request.update!(finished_at: Time.current)

    get "/workflows/test_workflow"

    assert_response :success
    assert_includes response.body, "Workflow is not loaded"
    assert_includes response.body, "Admitted"
    assert_includes response.body, "check Recent runs for the workflow result"
    assert_equal [@job.id], R3x::Dashboard::Workflow::Runs.new(workflow_key: "test_workflow").all.map { |run| run[:job_id] }
  end

  test "workflow detail run now returns not found for unknown workflow keys" do
    clear_tables

    post "/workflows/missing_workflow/runs"

    assert_response :not_found
  end

  test "workflow detail run now shows a safe message when enqueue fails" do
    SolidQueue::Job.stubs(:enqueue).raises(SolidQueue::Job::EnqueueError, "queue storage unavailable")

    assert_no_difference -> { SolidQueue::Job.count } do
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
    TestDbCleanup.clear_runtime_tables!
  end

  def claim_job!(job)
    process = SolidQueue::Process.create!(
      kind: "Worker",
      last_heartbeat_at: Time.current,
      pid: Process.pid,
      hostname: "test",
      metadata: "{}",
      name: "test-worker-#{job.id}",
      created_at: Time.current,
    )

    SolidQueue::ClaimedExecution.create!(job_id: job.id, process_id: process.id, created_at: 30.seconds.ago)
  end

  def create_dashboard_workflow(workflow_key:, trigger_key:, run_status: nil, recorded_at: nil)
    job_class_name = DashboardTestWorkflows.ensure_class(workflow_key.camelize)

    SolidQueue::RecurringTask.create!(
      key: "workflow:#{workflow_key}:#{trigger_key}",
      schedule: "0 * * * *",
      class_name: job_class_name,
      arguments: [trigger_key],
      queue_name: "default",
      static: false,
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

    SolidQueue::FailedExecution.create!(job_id: job.id, error: "#{workflow_key} failed", created_at: recorded_at)
    job
  end
end
