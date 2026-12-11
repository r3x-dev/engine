# frozen_string_literal: true

require "test_helper"

class R3x::Workflow::DeliveryTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup { R3x::Workflow::Delivery.delete_all }
  teardown { R3x::Workflow::Delivery.delete_all }

  test "confirmed responses survive a fresh lookup without sending again" do
    [{ "events" => [{ "id" => "event-1" }] }, {}].each_with_index do |response, index|
      key = "confirmed-#{index}"

      assert_equal response, R3x::Workflow::Delivery.record!(key:) { response }
      assert_equal response, R3x::Workflow::Delivery.record!(key:) { flunk "Repeated delivery" }
    end
  end

  test "unknown failures and invalid responses leave a pending attempt" do
    assert_raises(ArgumentError) do
      R3x::Workflow::Delivery.record!(key: "failed") { raise ArgumentError, "connection lost" }
    end
    assert_raises(RuntimeError) do
      R3x::Workflow::Delivery.record!(key: "invalid") { false }
    end

    %w[failed invalid].each do |key|
      assert_nil R3x::Workflow::Delivery.find_by!(key:).response
      error = assert_raises(RuntimeError) do
        R3x::Workflow::Delivery.record!(key:) { flunk "Repeated uncertain delivery" }
      end

      assert_match(/Pending delivery/, error.message)
    end
  end

  test "only the owned pending attempt can be released" do
    attempt = R3x::Workflow::Delivery.create!(key: "release")
    attempt.release!
    replacement = R3x::Workflow::Delivery.create!(key: "release")

    assert_raises(RuntimeError) { attempt.release! }
    assert R3x::Workflow::Delivery.exists?(replacement.id)

    replacement.update!(response: {})

    assert_raises(RuntimeError) { replacement.release! }
    assert_equal({}, replacement.reload.response)
  end

  test "a replacement cannot be confirmed by the previous owner" do
    replacement = nil
    error = assert_raises(RuntimeError) do
      R3x::Workflow::Delivery.record!(key: "replaced") do |attempt|
        attempt.release!
        replacement = R3x::Workflow::Delivery.create!(key: "replaced")
        { "message_id" => "old-attempt" }
      end
    end

    assert_match(/claim was lost/, error.message)
    assert_nil replacement.reload.response
  end

  test "claims cannot be hidden in an outer transaction" do
    [true, false].each do |joinable|
      error = assert_raises(RuntimeError) do
        R3x::Workflow::Delivery.transaction(joinable:) do
          R3x::Workflow::Delivery.record!(key: "transaction") { flunk "Uncommitted claim" }
        end
      end

      assert_match(/outside a transaction/, error.message)
      assert_empty R3x::Workflow::Delivery.all
    end
  end

  test "concurrent connections commit one claim before sending" do
    start = Queue.new
    entered = Queue.new
    release = Queue.new
    outcomes = Queue.new
    workers = 2.times.map do
      Thread.new do # rubocop:disable ThreadSafety/NewThread -- Verify competing claims on independent connections.
        R3x::Workflow::Delivery.with_connection do
          start.pop
          result = R3x::Workflow::Delivery.record!(key: "concurrent") do
            entered << true
            release.pop
            { "message_id" => "sent-once" }
          end
          outcomes << result
        end
      rescue StandardError => error
        outcomes << error
      end
    end
    2.times { start << true }

    assert entered.pop(timeout: 10), "Delivery owner did not enter"

    rejected = outcomes.pop(timeout: 10)

    assert_instance_of RuntimeError, rejected
    assert_match(/Pending delivery/, rejected.message)
    assert_empty entered
    assert_nil R3x::Workflow::Delivery.find_by!(key: "concurrent").response

    release << true

    assert_equal({ "message_id" => "sent-once" }, outcomes.pop(timeout: 10))
    workers.each(&:value)
  ensure
    2.times { release << true } if release
    workers&.each { |worker| worker.join(10) }
  end
end
