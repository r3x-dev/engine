# frozen_string_literal: true

require "test_helper"
require "rubocop"
require_relative "../../../../.rubocop/cop/r3x/avoid_hash_tap"

module RuboCop
  module Cop
    module R3x
      class AvoidHashTapTest < ActiveSupport::TestCase
        test "flags tap on hash literals" do
          assert_equal 1, investigate("{ timeout: 1 }.tap { |options| options[:ssl] = true }").size
        end

        test "allows tap on other receivers and ordinary hashes" do
          ["options.tap { |value| value.call }", "{ timeout: 1 }"].each do |source|
            assert_empty investigate(source), source
          end
        end

        private

        def investigate(source)
          config = RuboCop::Config.new("R3x/AvoidHashTap" => { "Enabled" => true })
          cop = AvoidHashTap.new(config)
          RuboCop::Cop::Commissioner.new([cop]).investigate(RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f)).offenses
        end
      end
    end
  end
end
