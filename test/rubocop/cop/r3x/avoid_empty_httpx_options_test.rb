# frozen_string_literal: true

require "test_helper"
require "rubocop"
require_relative "../../../../.rubocop/cop/r3x/avoid_empty_httpx_options"

module RuboCop
  module Cop
    module R3x
      class AvoidEmptyHttpxOptionsTest < ActiveSupport::TestCase
        test "flags both forms of literal empty options" do
          source = <<~RUBY
            HTTPX.with({})
            HTTPX.with(headers: {})
            ::HTTPX.with({})
          RUBY

          assert_equal ["HTTPX.with({})", "HTTPX.with(headers: {})", "::HTTPX.with({})"], offense_sources(source)
        end

        test "allows configured options and explicit block sessions" do
          source = <<~RUBY
            HTTPX.get(url)
            HTTPX.with(headers: { "User-Agent" => "worker" })
            HTTPX.with(headers: {}, timeout: { connect_timeout: 5 })
            HTTPX.with(headers: {}, **options)
            HTTPX.with(options)
            OtherHTTP.with({})
            HTTPX.with({}) { |session| session.get(url) }
          RUBY

          assert_empty offense_sources(source)
        end

        test "allows options built at runtime" do
          source = <<~RUBY
            def build_session(token: nil)
              headers = {}
              headers["Authorization"] = token if token.present?
              HTTPX.with(headers:)
            end
          RUBY

          assert_empty offense_sources(source)
        end

        private

        def offense_sources(source)
          config = RuboCop::Config.new("R3x/AvoidEmptyHttpxOptions" => { "Enabled" => true })
          cop = AvoidEmptyHttpxOptions.new(config)
          processed_source = RuboCop::ProcessedSource.new(source, RUBY_VERSION.to_f)
          offenses = RuboCop::Cop::Commissioner.new([cop]).investigate(processed_source).offenses

          offenses.map { |offense| offense.location.source }
        end
      end
    end
  end
end
