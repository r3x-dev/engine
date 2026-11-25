# frozen_string_literal: true

require "test_helper"

module R3x
  module Validators
    class TimezoneTest < ActiveSupport::TestCase
      class DummyModel
          include ActiveModel::Validations

          attr_reader :timezone

          validates_with R3x::Validators::Timezone, timezone_field: :timezone

          def initialize(timezone:)
            @timezone = timezone
          end
      end

      test "accepts IANA timezone names" do
        assert_nothing_raised do
          R3x::Validators::Timezone.validate!("Europe/Paris")
        end
      end

      test "accepts Rails timezone names" do
        assert_nothing_raised do
          R3x::Validators::Timezone.validate!("Pacific Time (US & Canada)")
        end
      end

      test "accepts ActiveSupport timezone objects" do
        timezone = ActiveSupport::TimeZone["Pacific Time (US & Canada)"]

        assert_nothing_raised do
          R3x::Validators::Timezone.validate!(timezone)
        end

        assert_equal "America/Los_Angeles", R3x::Validators::Timezone.normalize(timezone)
      end

      test "accepts TZInfo timezone objects" do
        timezone = TZInfo::Timezone.get("America/Los_Angeles")

        assert_nothing_raised do
          R3x::Validators::Timezone.validate!(timezone)
        end

        assert_equal "America/Los_Angeles", R3x::Validators::Timezone.normalize(timezone)
      end

      test "rejects invalid timezone" do
        error = assert_raises(ArgumentError) do
          R3x::Validators::Timezone.validate!("Mars/Olympus")
        end

        assert_equal "timezone: 'Mars/Olympus' is not a valid timezone", error.message
      end

      test "normalize returns TZInfo name for Rails timezone" do
        assert_equal "America/Los_Angeles", R3x::Validators::Timezone.normalize("Pacific Time (US & Canada)")
      end

      test "normalize returns TZInfo name for IANA timezone" do
        assert_equal "Europe/Paris", R3x::Validators::Timezone.normalize("Europe/Paris")
      end

      test "normalize canonicalizes UTC aliases" do
        assert_equal "UTC", R3x::Validators::Timezone.normalize("UTC")
        assert_equal "UTC", R3x::Validators::Timezone.normalize("Etc/UTC")
      end

      test "allows blank timezone" do
        assert_predicate DummyModel.new(timezone: ""), :valid?
        assert_predicate DummyModel.new(timezone: nil), :valid?
      end

      test "ActiveModel form rejects invalid timezone" do
        model = DummyModel.new(timezone: "Mars/Olympus")

        assert_not_predicate model, :valid?
        assert_includes model.errors[:timezone], "timezone: 'Mars/Olympus' is not a valid timezone"
      end
    end
  end
end
