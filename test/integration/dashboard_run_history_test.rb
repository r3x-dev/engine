# frozen_string_literal: true

require "test_helper"

class DashboardRunHistoryTest < ActionDispatch::IntegrationTest
  WORKFLOW_CLASS = DashboardTestWorkflows.ensure_class("HistoryWorkflow").freeze

  setup { TestDbCleanup.clear_runtime_tables! }

  test "the activity card opens the same 24-hour population it counts" do
    freeze_time do
      completed = create_job(finished_at: 24.hours.ago)
      resumed = create_job(scheduled_at: 3.days.ago)
      resumed.executions.create!(created_at: 2.hours.ago)
      sleeping = create_job(scheduled_at: 1.hour.ago)
      sleeping.update!(serialized_params: sleeping.serialized_params.merge("resumptions" => 1))
      create_job(finished_at: 24.hours.ago - 1.second)
      create_job(scheduled_at: 1.hour.from_now)

      get "/"

      assert_response :success
      activity_card = css_select(".stat-link").find { |card| card.at_css(".label").text == "Recent activity (24h)" }

      assert_equal "3", activity_card.at_css("strong").text
      get activity_card["href"]

      assert_response :success
      assert_select 'select[name="activity"] option[selected]', text: "Last 24 hours"
      assert_equal [completed, resumed, sleeping].map { |job| workflow_run_path(job.id) }.sort, run_links.sort
    end
  end

  test "history pages keep filters and sort tied runs by job ID" do
    freeze_time do
      failed = Array.new(51) { create_job(finished_at: 1.hour.ago, error: "failed") }
      create_job(finished_at: 2.hours.ago)
      create_job(finished_at: 25.hours.ago, error: "old failure")
      expected_links = failed.sort_by(&:id).reverse.map { |job| workflow_run_path(job.id) }
      filters = { activity: "24h", workflow: "history_workflow", status: "failed" }

      get workflow_runs_path, params: filters

      assert_response :success
      assert_select ".page-header p", text: /50 runs per page/
      assert_equal expected_links.first(50), run_links
      assert_select 'a[rel="prev"]', count: 0
      assert_select 'a[rel="next"][href=?]', workflow_runs_path(**filters, page: 2), text: "Older"
      get css_select('a[rel="next"]').first["href"]

      assert_response :success
      assert_equal expected_links.last(1), run_links
      assert_select 'a[rel="next"]', count: 0
      assert_select 'a[rel="prev"][href=?]', workflow_runs_path(filters), text: "Newer"
      assert_select 'a[aria-current="true"]', text: "Failed"
      assert_select "a[href=?]", workflow_runs_path(**filters.except(:status)), text: "All"
      assert_select "a[href=?]", workflow_runs_path, text: "Reset"
    end
  end

  test "an empty later page links back to the first matching runs with filters intact" do
    job = create_job(finished_at: 1.hour.ago, error: "failed")
    filters = { activity: "24h", workflow: "history_workflow", status: "failed" }

    get workflow_runs_path, params: filters.merge(page: 3)

    assert_response :success
    assert_select ".empty", text: "No runs on this page."
    assert_select 'a[rel="first"][href=?]', workflow_runs_path(filters), text: "First page"
    get css_select('a[rel="first"]').first["href"]

    assert_equal [workflow_run_path(job.id)], run_links
  end

  private

  def create_job(**attributes)
    DashboardJobRows.create_job!(
      job_class_name: WORKFLOW_CLASS, arguments: [], created_at: 3.days.ago, updated_at: 3.days.ago, **attributes,
    )
  end

  def run_links
    css_select("tbody a.button").map { |link| link["href"] }
  end
end
