# frozen_string_literal: true

require "test_helper"
require "rubocop"
require_relative "../../../../.rubocop/cop/r3x/prefer_logger_concern"

module RuboCop
  module Cop
    module R3x
      class PreferLoggerConcernTest < ActiveSupport::TestCase
        test "flags direct Rails logger access" do
          ["Rails.logger.info('message')", "::Rails.logger.warn('message')"].each do |source|
            assert_equal 1, investigate(source).size, source
          end
        end

        test "allows concern logger and other namespaces" do
          ["logger.info('message')", "Other::Rails.logger.info('message')"].each do |source|
            assert_empty investigate(source), source
          end
        end

        private

        def investigate(source)
          config = RuboCop::Config.new("R3x/PreferLoggerConcern" => { "Enabled" => true })
          cop = PreferLoggerConcern.new(config)
          RuboCop::Cop::Commissioner.new([cop]).investigate(RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f)).offenses
        end
      end
    end
  end
end
