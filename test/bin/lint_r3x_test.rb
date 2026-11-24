# frozen_string_literal: true

require "test_helper"
require "tmpdir"
load Rails.root.join("bin/lint-r3x").to_s

class LintR3xTest < ActiveSupport::TestCase
  test "reports a missing class reference" do
    Dir.mktmpdir do |directory|
      agents = Pathname.new(directory).join("AGENTS.md")
      agents.write("`R3x::MissingClassForLint`")

      output, = capture_io { assert_not LintR3x.new(agents.to_s, root: directory).run }

      assert_includes output, "Class source not found: R3x::MissingClassForLint"
    end
  end

  test "checks references in agent instructions and nested skill markdown" do
    Dir.mktmpdir do |directory|
      root = Pathname.new(directory)
      root.join(".agents/skills/r3x-example/references").mkpath
      root.join("lib/r3x").mkpath
      root.join("lib/r3x/present.rb").write(<<~RUBY)
        module R3x
          class Present
            module Nested
            end
          end
        end
      RUBY
      root.join("AGENTS.md").write("`lib/r3x/present.rb` `R3x::Present`\n[skill](.agents/skills/r3x-example/SKILL.md#section)")
      root.join(".agents/skills/r3x-example/SKILL.md").write(<<~MARKDOWN)
        ## Section

        `R3x::Present::Nested`
        [detail](references/detail.md)
        [external](https://example.com/missing)
        [local](#caf%C3%A9)
        [second local](#caf%C3%A9-1)

        ## Café

        ## Café
      MARKDOWN
      root.join(".agents/skills/r3x-example/references/detail.md").write(<<~MARKDOWN)
        `lib/r3x/missing.rb` `R3x::Missing`
        [missing](missing.md#section)
        [stale heading](../SKILL.md#old-section)
      MARKDOWN

      output, = capture_io { assert_not LintR3x.new(root:).run }

      assert_includes output, "lib/r3x/missing.rb"
      assert_includes output, "R3x::Missing"
      assert_includes output, "missing.md"
      assert_includes output, ".agents/skills/r3x-example/references/detail.md"
      assert_includes output, "Heading not found: ../SKILL.md#old-section"
      assert_includes output, "FAIL - 4 stale reference(s)"
      assert_not_includes output, "File not found: lib/r3x/present.rb"
      assert_not_includes output, "Class source not found: R3x::Present"
    end
  end
end
