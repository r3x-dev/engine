# frozen_string_literal: true

require "test_helper"

module R3x
  class HtmlTest < ActiveSupport::TestCase
    test "extracts plain text from news fragments and collapses whitespace" do
      assert_equal "Café & news", Html.to_text(" <b>Café</b>\n &amp;   news ")
      assert_empty Html.to_text(nil)
    end
  end
end
