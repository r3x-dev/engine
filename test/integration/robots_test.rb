# frozen_string_literal: true

require "test_helper"

class RobotsTest < ActionDispatch::IntegrationTest
  test "robots policy is revalidated by content" do
    get "/robots.txt", headers: { "If-Modified-Since" => "Thu, 01 Jan 1970 00:00:00 GMT" }

    assert_response :ok
    assert_equal "User-agent: *\nDisallow: /\n", response.body
    assert_equal "text/plain", response.media_type
    assert_equal "no-cache", response.headers["Cache-Control"]
    assert_nil response.headers["Last-Modified"]
    etag = response.headers["ETag"]

    assert_predicate etag, :present?

    get "/robots.txt", headers: { "If-None-Match" => etag }

    assert_response :not_modified
    assert_empty response.body
  end
end
