# frozen_string_literal: true

require "test_helper"

module R3x
  class DiscordPollerTest < ActiveSupport::TestCase
    class MessageWorkflow < Workflow::Base
      self.queue_adapter = :solid_queue
      trigger :discord_message, key: :inbox, channel_id: "42", attachments: :images, run_per: :message

      def run
        ctx.trigger.payload
      end
    end

    class ImageWorkflow < Workflow::Base
      self.queue_adapter = :solid_queue
      trigger :discord_message, key: :inbox, channel_id: "42", attachments: :images, run_per: :attachment

      before_enqueue do |job|
        id = job.arguments.last.fetch(:trigger_payload).fetch("attachments").first.fetch("id")
        throw :abort if id == "99"
        raise ActiveRecord::Rollback if id == "98"
      end

      around_enqueue do |job, enqueue|
        id = job.arguments.last.fetch(:trigger_payload).fetch("attachments").first.fetch("id")
        ActiveRecord::Base.transaction(requires_new: true) do
          enqueue.call
          raise ActiveRecord::Rollback if id == "97"
        end
      end
    end

    class DiscardWorkflow < Workflow::Base
      self.queue_adapter = :solid_queue
      trigger :discord_message, key: :inbox, channel_id: "42", attachments: :images, run_per: :attachment
      limits_concurrency to: 1, key: "one", on_conflict: :discard
    end

    class SerialWorkflow < MessageWorkflow
      trigger :discord_message, key: :inbox, channel_id: "42", attachments: :images, run_per: :attachment
      limits_concurrency to: 1, key: "one", on_conflict: :block
    end

    CHANNEL_URL = "https://discord.com/api/v10/channels/42/messages"

    setup do
      R3x::Env.stubs(:fetch!).with("DISCORD_BOT_TOKEN").returns("test-token")
      R3x::Env.stubs(:fetch!).with("R3X_DISCORD_ALLOWED_AUTHOR_IDS").returns("1, 2")
      Workflow::Registry.stubs(:all).returns([MessageWorkflow, ImageWorkflow])
    end

    test "shares reads and catches up past a full page while new messages arrive" do
      head = stub_page({ limit: 1 }, [discord_message(100)])
      assert_no_difference("SolidQueue::Job.count") { DiscordPoller.from_registry.poll }
      assert_equal %w[100 100], TriggerCursor.order(:message_id).pluck(:message_id)
      assert_requested head, times: 1

      stub_page({ limit: 1 }, [discord_message(202)])
      attachments = %w[20 21 22].map { |id| { "id" => id, "content_type" => "image/png" } }
      history = 200.downto(102).map { |id| discord_message(id) } << discord_message(101, attachments:)
      first_page = stub_page({ limit: 100, after: "100" }, history)
      second_page = stub_page({ limit: 100, after: "200" }, [discord_message(203, attachments:), discord_message(202, attachments:), discord_message(201)])

      assert_difference("SolidQueue::Job.count", 8) { DiscordPoller.from_registry.poll }

      assert_requested first_page, times: 1
      assert_requested second_page, times: 1
      assert_equal %w[202 202], TriggerCursor.order(:message_id).pluck(:message_id)
      assert_equal [["101", %w[20 21 22]], ["202", %w[20 21 22]]], admitted(MessageWorkflow)
      assert_equal [["101", ["20"]], ["101", ["21"]], ["101", ["22"]], ["202", ["20"]], ["202", ["21"]], ["202", ["22"]]], admitted(ImageWorkflow)

      stub_page({ limit: 100, after: "202" }, [discord_message(203, attachments:)])

      assert_difference("SolidQueue::Job.count", 4) { DiscordPoller.from_registry.poll }
      assert_equal %w[203 203], TriggerCursor.order(:message_id).pluck(:message_id)
    end

    { "aborts" => "99", "rolls back" => "98", "rolls back a savepoint" => "97" }.each do |action, last_id|
      test "propagates the failure and rolls back earlier attachments when the third enqueue #{action}" do
        stub_page({ limit: 1 }, [])
        assert_no_difference("SolidQueue::Job.count") { DiscordPoller.from_registry.poll }

        ids = ["20", "21", last_id]
        attachments = ids.map { |id| { "id" => id, "content_type" => "image/png" } }
        stub_page({ limit: 100, after: "0" }, [discord_message(100, attachments:)])

        assert_raises(ActiveJob::EnqueueError) { DiscordPoller.from_registry.poll }
        assert_empty admitted(ImageWorkflow)
        assert_equal "0", TriggerCursor.find_by!(workflow_key: ImageWorkflow.workflow_key).message_id
        assert_equal [["100", ids]], admitted(MessageWorkflow)
      end
    end

    test "keeps the Discord payload out of SQL, enqueue and execution logs while retaining job correlation" do
      Workflow::Registry.stubs(:all).returns([MessageWorkflow])
      poller = DiscordPoller.from_registry
      stub_page({ limit: 1 }, [])
      poller.poll
      images = [{ "id" => "123456789012345678", "content_type" => "image/png" }]
      message = discord_message(100, attachments: images).merge("content" => "Private poster caption")
      stub_page({ limit: 100, after: "0" }, [message])

      enqueue_log = capture_logged_output { poller.poll }
      job = SolidQueue::Job.find_by!(class_name: MessageWorkflow.name)
      perform_log = capture_logged_output do
        payload = ActiveJob::Base.execute(job.arguments)

        assert_equal message.fetch("content"), payload.fetch("content")
      end

      retry_log = capture_logged_output do
        SolidQueue::Job.with_connection do |db|
          db.unprepared_statement { ActiveJob::Base.deserialize(job.arguments).retry_job(wait: 1.minute) }
        end
      end

      assert_match(/UPDATE .*trigger_cursors/, enqueue_log)
      assert_equal 2, SolidQueue::Job.where(active_job_id: job.active_job_id).count
      [enqueue_log, perform_log, retry_log].each do |log|
        assert_includes log, job.active_job_id
        assert_not_includes log, message.fetch("content")
        assert_not_includes log, images.first.fetch("id")
      end
    end

    test "keeps the payload private when a worker releases a blocked attachment" do
      Workflow::Registry.stubs(:all).returns([SerialWorkflow])
      poller = DiscordPoller.from_registry
      stub_page({ limit: 1 }, [])
      poller.poll
      images = %w[20 123456789012345678].map { |id| { "id" => id, "content_type" => "image/png" } }
      message = discord_message(100, attachments: images).merge("content" => "Private poster caption")
      stub_page({ limit: 100, after: "0" }, [message])
      poller.poll

      jobs = SolidQueue::Job.where(class_name: SerialWorkflow.name).order(:id)

      assert_equal %i[ready blocked], jobs.map(&:status)
      worker = SolidQueue::Process.create!(kind: "Worker", name: "test", pid: Process.pid, hostname: "test", last_heartbeat_at: Time.current)
      log = capture_logged_output { SolidQueue::ReadyExecution.claim(["*"], 1, worker.id).sole.perform }

      assert_equal %i[finished ready], jobs.reload.map(&:status)
      assert_includes log, jobs.first.active_job_id
      assert_not_includes log, message.fetch("content")
      assert_not_includes log, images.last.fetch("id")
    end

    {
      "numeric author ID"  => { "author" => { "id" => 1 } },
      "null author ID"     => { "author" => { "id" => nil } },
      "null content"       => { "content" => nil },
      "ambiguous image ID" => { "attachments" => %w[image/png video/mp4].map { |type| { "id" => "20", "content_type" => type } } },
    }.each do |description, fields|
      test "#{description} cannot be enqueued or advance the cursor" do
        poller = DiscordPoller.from_registry
        stub_page({ limit: 1 }, [discord_message(10)])
        poller.poll
        message = discord_message(11, attachments: [{ "id" => "20", "content_type" => "image/png" }])
        stub_page({ limit: 100, after: "10" }, [message.merge(fields)])

        assert_raises(ArgumentError) { poller.poll }
        assert_equal %w[10 10], TriggerCursor.pluck(:message_id)
        assert_empty SolidQueue::Job.all
      end
    end

    test "rejects a head from another channel before seeding any subscription" do
      stub_page({ limit: 1 }, [discord_message(400).merge("channel_id" => "43")])

      assert_raises(ArgumentError) { DiscordPoller.from_registry.poll }
      assert_empty TriggerCursor.all
    end

    test "rejects the whole page before advancing past a message from another channel" do
      poller = DiscordPoller.from_registry
      stub_page({ limit: 1 }, [discord_message(10)])
      poller.poll
      images = [{ "id" => "20", "content_type" => "image/png" }]
      stub_page({ limit: 100, after: "10" }, [discord_message(400).merge("channel_id" => "43"), discord_message(11, attachments: images)])

      assert_raises(ArgumentError) { poller.poll }
      assert_equal %w[10 10], TriggerCursor.pluck(:message_id)
      assert_empty SolidQueue::Job.all
    end

    test "a concurrency discard rolls back the entire message" do
      Workflow::Registry.stubs(:all).returns([DiscardWorkflow])
      stub_page({ limit: 1 }, [])
      poller = DiscordPoller.from_registry
      poller.poll
      images = %w[20 21].map { |id| { "id" => id, "content_type" => "image/png" } }
      stub_page({ limit: 100, after: "0" }, [discord_message(100, attachments: images)])

      assert_raises(ActiveJob::EnqueueError) { poller.poll }
      assert_empty admitted(DiscardWorkflow)
      assert_equal "0", TriggerCursor.find_by!(workflow_key: DiscardWorkflow.workflow_key).message_id
    end

    test "unreadable HTTP responses defer the poll without logging response data" do
      poller = DiscordPoller.from_registry
      [Zlib::BufError, Zlib::DataError, Zlib::NeedDict, HTTPX::Parser::Error].each do |type|
        stub_request(:get, CHANNEL_URL).with(query: { limit: 1 }).to_raise(type.new("private response"))

        log = capture_logged_output { poller.poll }

        assert_includes log, type.name
        assert_not_includes log, "private response"
        assert_empty TriggerCursor.all
      end
    end

    test "a transient Discord outage leaves the cursor for the next poll" do
      poller = DiscordPoller.from_registry
      stub_request(:get, CHANNEL_URL).with(query: { limit: 1 }).to_return(status: 503)

      assert_includes capture_logged_output { poller.poll }, "503"
      assert_empty TriggerCursor.all

      [
        EOFError.new("descriptor closed"), Errno::EPIPE.new,
        Timeout::Error.new("Discord request timed out"),
        HTTPX::Connection::HTTP2::GoawayError.new(:no_error, 1),
        HTTPX::TLSError.new("unexpected eof while reading")
      ].each do |error|
        stub_request(:get, CHANNEL_URL).with(query: { limit: 1 }).to_raise(error)

        assert_includes capture_logged_output { poller.poll }, error.message
        assert_empty TriggerCursor.all
      end

      invalid_certificate = HTTPX::TLSError.new("certificate verify failed")
      stub_request(:get, CHANNEL_URL).with(query: { limit: 1 }).to_raise(invalid_certificate)
      assert_raises(HTTPX::TLSError) { poller.poll }

      stub_page({ limit: 1 }, [discord_message(100)])
      poller.poll

      assert_equal %w[100 100], TriggerCursor.pluck(:message_id)
    end

    private

    def stub_page(query, messages)
      stub_request(:get, CHANNEL_URL).with(query:).to_return(
        status: 200, body: MultiJSON.generate(messages), headers: { "Content-Type" => "application/json" },
      )
    end

    def discord_message(id, attachments: [])
      { "id" => id.to_s, "channel_id" => "42", "author" => { "id" => "1" }, "content" => "Poster", "attachments" => attachments }
    end

    def admitted(workflow_class)
      SolidQueue::Job.where(class_name: workflow_class.name).order(:id).map do |job|
        payload = job.arguments.fetch("arguments").last.fetch("trigger_payload")
        [payload.fetch("message_id"), payload.fetch("attachments").pluck("id")]
      end
    end
  end
end
