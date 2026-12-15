# frozen_string_literal: true

module R3x
  module Dashboard
    module ApplicationHelper
      TONE_BY_STATUS = {
        "blocked"   => "warn",
        "failed"    => "danger",
        "finished"  => "ok",
        "queued"    => "info",
        "running"   => "info",
        "scheduled" => "info",
        "sleeping"  => "info",
      }.freeze

      def dashboard_outcome_window
        distance_of_time_in_words(::Dashboard::Run.outcome_window)
      end

      def dashboard_status_label(status)
        status.to_s.humanize
      end

      def dashboard_tracking?(status)
        %w[finished failed].exclude?(status)
      end

      def dashboard_tone_for(value)
        TONE_BY_STATUS.fetch(value, "muted")
      end

      def dashboard_pill(label, tone, title: nil, class_name: nil)
        classes = ["pill", tone, class_name].compact.join(" ")
        options = { class: classes }
        options[:title] = title if title.present?

        content_tag(:span, label, options)
      end

      def dashboard_status_pill(status, error: nil)
        dashboard_pill(
          dashboard_status_label(status),
          dashboard_tone_for(status),
          title: error.present? ? dashboard_error_summary(error) : nil,
        )
      end

      def dashboard_result_link(run)
        return tag.span("No result", class: "muted") unless run

        failed = run.fetch(:status) == "failed"
        title = dashboard_error_summary(run[:error]) if run[:error].present?
        link_to workflow_run_path(run.fetch(:job_id)), class: "run-summary #{run.fetch(:status)}", title: do
          label = failed ? dashboard_icon_label(:failure, "Failed") : dashboard_icon_label(:success, "Succeeded")
          safe_join([label, dashboard_summary_time(run.fetch(:recorded_at))], " ")
        end
      end

      def dashboard_current_run(workflow)
        run = workflow.fetch(:current)
        return tag.span("—", class: "muted", title: "No unfinished runs") unless run

        status = run.fetch(:status)
        icon = { "running" => :launch, "sleeping" => :sleep }.fetch(status, :history)
        wake_up = status == "sleeping" && run[:scheduled_at]&.future?
        parts = [dashboard_icon_label(icon, wake_up ? "Sleeping until" : dashboard_status_label(status))]
        parts << dashboard_summary_time(run.fetch(:scheduled_at)) if wake_up || status == "scheduled"
        others = workflow.fetch(:unfinished_count) - 1
        parts << tag.span("+#{others}", title: pluralize(others, "other unfinished run")) if others.positive?

        link_to safe_join(parts, " "), workflow_run_path(run.fetch(:job_id)), class: "run-summary #{status}"
      end

      def dashboard_summary_time(time)
        local = dashboard_display_time(time)
        format = local.to_date == local.time_zone.today ? "%H:%M" : "%d %b %H:%M"
        time_tag(local, local.strftime(format), datetime: local.iso8601, title: dashboard_timestamp_text(local))
      end

      def dashboard_next_trigger(time, compact: false)
        return "Unavailable" if ::Dashboard::Schedules.unavailable

        return "Manual only" unless time

        compact ? dashboard_summary_time(time) : dashboard_timestamp(time)
      end

      def dashboard_timestamp(time)
        return content_tag(:span, "Never", class: "muted") if time.blank?

        displayed_time = dashboard_display_time(time)
        formatted_time = dashboard_timestamp_text(displayed_time)

        time_tag(displayed_time, formatted_time, datetime: displayed_time.iso8601, title: formatted_time)
      end

      def dashboard_log_time(time)
        return content_tag(:span, "--:--:--", class: "muted") if time.blank?

        displayed_time = dashboard_display_time(time)

        time_tag(
          displayed_time,
          displayed_time.strftime("%H:%M:%S"),
          datetime: displayed_time.iso8601,
          title: displayed_time.strftime("%Y-%m-%d %H:%M:%S %Z"),
        )
      end

      def dashboard_log_level_label(level)
        level.to_s.upcase
      end

      def dashboard_log_level_tone(level)
        case level.to_s
        when "info"
          "info"
        when "warn"
          "warn"
        when "error", "fatal"
          "danger"
        else
          "muted"
        end
      end

      def dashboard_log_state_empty_message(refreshable:, empty_message:)
        return "Waiting for first log line..." if refreshable

        empty_message
      end

      def dashboard_duration(start_time, end_time = nil)
        return content_tag(:span, "Unknown", class: "muted") if start_time.blank?

        finish_time = end_time || Time.current
        total_seconds = [(finish_time - start_time).to_i, 0].max

        hours, remainder = total_seconds.divmod(3600)
        minutes, seconds = remainder.divmod(60)

        format("%02d:%02d:%02d", hours, minutes, seconds)
      end

      def dashboard_trigger_label(trigger_entry)
        mode = trigger_entry.fetch(:mode)
        cron = trigger_entry[:cron]

        return "Schedule: #{cron}" if cron.present?

        { "manual" => "Manual", "observed" => "Observed trigger" }.fetch(mode.to_s, mode.to_s.humanize)
      end

      def dashboard_trigger_kind(trigger_entry)
        {
          "manual"    => "Manual",
          "observed"  => "Observed",
          "schedule"  => "Schedule",
          "scheduled" => "Schedule",
        }.fetch(trigger_entry.fetch(:mode).to_s, trigger_entry.fetch(:mode).to_s.humanize)
      end

      def dashboard_trigger_details(trigger_entry)
        visible_details = if trigger_entry[:cron].present?
          dashboard_schedule_trigger_label(trigger_entry[:cron])
        else
          dashboard_trigger_key_label(trigger_entry[:unique_key])
        end
        return visible_details if trigger_entry[:unique_key].blank?

        content_tag(:span, visible_details, title: trigger_entry[:unique_key])
      end

      def dashboard_trigger_key_label(trigger_key)
        return "manual/default" if trigger_key.blank?

        _type, details = trigger_key.to_s.split(":", 2)
        details.presence || trigger_key
      end

      def dashboard_run_trigger_label(run)
        return "manual/default" if run[:trigger_key].blank?

        task = ::Dashboard::Schedules.for_trigger(workflow_key: run.fetch(:workflow_key), trigger_key: run.fetch(:trigger_key))
        task ? dashboard_schedule_trigger_label(task.schedule) : dashboard_trigger_key_label(run[:trigger_key])
      end

      def dashboard_workflow_link(run)
        link_to run.fetch(:workflow_title), workflow_path(run.fetch(:workflow_key))
      end

      def dashboard_error_summary(text)
        truncate(dashboard_error_details(text).summary, length: 160, separator: " ")
      end

      def dashboard_error_body(text)
        dashboard_error_details(text).body
      end

      def dashboard_error_details_visible?(text)
        body = dashboard_error_body(text)
        body.present? && dashboard_error_summary(text) != body
      end

      def dashboard_structured_error(text)
        dashboard_error_details(text).structured
      end

      def dashboard_icon(name)
        icon_name, variant = {
          alert: ["exclamation-triangle", :outline],
          failure: ["x-circle", :outline],
          history: ["clock", :outline],
          launch: ["play", :solid],
          logs: ["document-text", :outline],
          sleep: ["moon", :outline],
          success: ["check", :outline],
          workflow: ["queue-list", :outline],
        }.fetch(name)

        icon_html = Heroicon::Icon.render(name: icon_name, variant:, options: { class: "icon" }, path_options: {})
        content_tag(:span, raw(icon_html), class: "icon")
      end

      def dashboard_icon_label(name, text)
        safe_join([dashboard_icon(name), content_tag(:span, text)], " ")
      end

      def dashboard_run_filter_path(status:, workflow_key:, activity:, page: 1)
        params = {}
        params[:workflow] = workflow_key if workflow_key.present?
        params[:status] = status if status.present?
        params[:activity] = activity if activity.present?
        params[:page] = page if page > 1

        workflow_runs_path(params)
      end

      def dashboard_workflow_sort_aria(sort_key, active_sort:, active_direction:)
        return "none" unless active_sort == sort_key.to_s

        (active_direction == "desc") ? "descending" : "ascending"
      end

      def dashboard_workflow_sort_link(label, sort_key, active_sort:, active_direction:)
        sort_key = sort_key.to_s
        next_direction = if active_sort == sort_key
          (active_direction == "desc") ? "asc" : "desc"
        else
          Workflow::Summaries.default_direction_for(sort_key)
        end

        active = active_sort == sort_key

        path = workflows_path(sort: sort_key, direction: next_direction, anchor: "workflows-catalog")
        link_to path, class: "sort-link#{" active" if active}" do
          safe_join(
            [
              content_tag(:span, label, class: "sort-label"),
              content_tag(:span, class: "sort-carets", "aria-hidden": "true") do
                safe_join(
                  [
                    content_tag(:span, "", class: "sort-caret sort-caret-up#{" active" if active && active_direction == "asc"}"),
                    content_tag(:span, "", class: "sort-caret sort-caret-down#{" active" if active && active_direction == "desc"}"),
                  ],
                )
              end,
            ],
          )
        end
      end

      private

      def dashboard_display_time(time)
        time.in_time_zone(dashboard_time_zone_name)
      end

      def dashboard_timestamp_text(time)
        dashboard_display_time(time).strftime("%d.%m.%Y %H:%M:%S %Z")
      end

      def dashboard_schedule_trigger_label(schedule)
        %(schedule:"#{schedule}")
      end

      def dashboard_time_zone_name
        @dashboard_time_zone_name ||= begin
          timezone_name = R3x::Env.fetch("R3X_TIMEZONE")
          timezone_name.present? ? R3x::Validators::Timezone.normalize(timezone_name) : Time.zone.tzinfo.identifier
        end
      end

      def dashboard_error_details(text)
        ErrorDetails.new(text)
      end
    end
  end
end
