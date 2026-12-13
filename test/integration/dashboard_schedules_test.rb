# frozen_string_literal: true

require "test_helper"

class DashboardSchedulesTest < ActionDispatch::IntegrationTest
  URL = "http://scheduler:7001/schedules"

  def run
    with_env("R3X_JOBS_IN_PUMA" => "false", "R3X_SCHEDULER_URL" => "http://scheduler:7001") { super }
  end

  def task
    {
      key: "workflow:clock:schedule:daily",
      class_name: "Workflows::Clock",
      schedule: "0 7 * * * UTC",
      queue_name: "default",
      priority: nil,
    }
  end

  test "each page reads the current schedule once, including before the first run" do
    request = stub_request(:get, URL).to_return_json(body: [task]).then.to_return_json(body: [])

    get "/workflows/clock"

    assert_response :success
    assert_includes response.body, "0 7 * * * UTC"
    assert_requested request, times: 1

    get "/workflows"

    assert_response :success
    assert_not_includes response.body, "Clock"
    assert_not_includes response.body, "Schedules unavailable"
    assert_requested request, times: 2
  end

  test "valid workflow names with non-ASCII characters survive the round trip" do
    stub_request(:get, URL).to_return_json(body: [task.merge(class_name: "Workflows::Café", key: "workflow:café:schedule:daily")])

    get "/workflows/caf%C3%A9"

    assert_response :success
    assert_includes response.body, "0 7 * * * UTC"
  end

  test "an outage keeps history visible and hides Run now" do
    failed = DashboardJobRows.create_job!(job_class_name: "Workflows::Clock", arguments: [], queue_name: "legacy",
      finished_at: 1.minute.ago, created_at: 2.minutes.ago, error: "broken")
    stub_request(:get, URL).to_timeout

    get "/workflows"

    assert_response :success
    assert_includes response.body, "Clock"
    assert_includes response.body, "Schedules unavailable"
    assert_not_includes response.body, "Manual only"
    assert_select "form[action=?]", "/workflows/clock/runs", count: 0

    get "/workflow-runs"

    assert_response :success
    assert_select "a[href=?]", "/workflow-runs/#{failed.id}"
  end

  test "status and log polling and rerun do not contact the scheduler" do
    failed = DashboardJobRows.create_job!(job_class_name: "Workflows::Clock", arguments: ["schedule:daily"], queue_name: "legacy",
      finished_at: 1.minute.ago, created_at: 2.minutes.ago, error: "broken")
    request = stub_request(:get, URL).to_timeout

    get "/workflow-runs/#{failed.id}.json"

    assert_response :success
    assert_equal "failed", response.parsed_body.fetch("status")
    get "/workflow-runs/#{failed.id}/logs"

    assert_response :success
    post "/workflow-runs/#{failed.id}/rerun"

    assert_response :see_other
    assert_equal "legacy", Dashboard::EnqueueRequest.admissions.sole.queue_name
    get "#{response.location}.json"

    assert_response :success
    assert_equal "queued", response.parsed_body.fetch("status")
    assert_not_requested request
  end

  test "a stale form cannot submit to a historical queue when the scheduler goes offline" do
    DashboardJobRows.create_job!(job_class_name: "Workflows::Clock", arguments: [], queue_name: "legacy",
      finished_at: 1.minute.ago, created_at: 2.minutes.ago)
    stub_request(:get, URL).to_return(status: 503).times(2).then.to_return_json(body: [task.merge(queue_name: "current")])

    assert_no_difference -> { Dashboard::EnqueueRequest.admissions.count } do
      post "/workflows/clock/runs"

      assert_response :service_unavailable
      post "/workflows/clock/runs", params: { trigger_key: "schedule:daily" }

      assert_response :service_unavailable
    end

    post "/workflows/clock/runs"

    assert_response :see_other
    assert_equal "current", Dashboard::EnqueueRequest.admissions.sole.queue_name
  end

  test "an unreachable schedule-only workflow is not reported as unknown during an outage" do
    stub_request(:get, URL).to_return_json(body: [task]).then.to_timeout.then.to_return_json(body: [])

    get "/workflows/clock"

    assert_response :success
    get "/workflows/clock"

    assert_response :service_unavailable
    assert_includes response.body, "Schedules unavailable"
    get "/workflows/clock"

    assert_response :not_found
  end

  test "an invalid scheduler URL keeps the dashboard available" do
    with_env("R3X_SCHEDULER_URL" => "bad address") { get "/workflows" }

    assert_response :success
    assert_includes response.body, "Schedules unavailable"
  end

  test "invalid schedule responses do not leak partial results into the catalog" do
    [
      { key: "workflow:clock:schedule:daily" },
      task.merge(key: "workflow:clock: "),
      task.merge(key: "workflow:../clock:schedule:daily"),
      task.merge(class_name: "CleanupJob"),
      task.merge(class_name: "Workflows::Other"),
      task.merge(queue_name: " "),
      task.merge(schedule: "bad cron"),
    ].each do |invalid|
      stub_request(:get, URL).to_return_json(body: [task, invalid])

      get "/workflows"

      assert_response :success
      assert_includes response.body, "Schedules unavailable", invalid.inspect
      assert_not_includes response.body, "Clock"
    end
  end
end
