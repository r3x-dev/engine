# frozen_string_literal: true

require "test_helper"
require "open3"
require "timeout"
require "tmpdir"

class DiscordSchedulerTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  class SchedulerDatabase < ActiveRecord::Base
    self.abstract_class = true
  end

  test "jobs-scheduler exits on invalid Discord config and on a fatal polling error" do
    with_scheduler_database(standalone: true) do |env, _dir|
      assert_discord_scheduler_failures(env, "bin/jobs-scheduler")
    end
  end

  %w[fork async].each do |mode|
    test "scheduler in #{mode} mode finishes an in-flight Discord read before exiting" do
      standalone = mode == "fork"
      with_scheduler_database(broken_cursor: false, standalone:) do |env, dir|
        command = standalone ? ["bin/jobs-scheduler"] : puma_command(dir)
        output, status = stop_during_poll(env, dir, mode, command, signal: :INT, response: "release")

        assert_predicate status, :success?, output
        assert_equal "123", SchedulerDatabase.with_connection { |db| db.select_value("SELECT message_id FROM trigger_cursors") }
      end
    end

    %i[TERM USR1 USR2].each do |signal|
      test "combined Puma in #{mode} mode reports a fatal poll error during SIG#{signal}" do
        with_scheduler_database(broken_cursor: false) do |env, dir|
          env["WEB_CONCURRENCY"] = "1" if signal == :USR1
          output, status = stop_during_poll(env, dir, mode, puma_command(dir), signal:, response: "fail")

          assert_equal 1, status.exitstatus, output
          assert_includes output, "Missing poll dependency"
          assert_includes output, "Shutdown Scheduler"
          assert_includes output, "- Goodbye!" if signal == :TERM

          assert_no_queue_processes
        end
      end
    end
  end

  test "combined Puma in fork mode exits on invalid Discord config and on a fatal polling error" do
    with_scheduler_database do |env, dir|
      assert_discord_scheduler_failures(env, *puma_command(dir))
    end
  end

  test "combined Puma in async mode stops gracefully and exits one on invalid Discord config" do
    with_scheduler_database do |env, dir|
      env["SOLID_QUEUE_SUPERVISOR_MODE"] = "async"
      output, status = Open3.capture2e(env, "timeout", "-k", "3", "30", *puma_command(dir))

      assert_equal 1, status.exitstatus, output
      assert_includes output, "Missing DISCORD_BOT_TOKEN"
      assert_not_includes output, "Started Scheduler"
      assert_includes output, "Shutdown Supervisor(async)"
      assert_includes output, "- Goodbye!"
      assert_no_queue_processes
    end
  end

  test "combined Puma in async mode drains Solid Queue and exits one on a fatal Discord polling error" do
    with_scheduler_database do |env, dir|
      env["SOLID_QUEUE_SUPERVISOR_MODE"] = "async"
      env["DISCORD_BOT_TOKEN"] = "test"
      output, status = Open3.capture2e(env, "timeout", "-k", "3", "30", *puma_command(dir))

      assert_equal 1, status.exitstatus, output
      assert_match(/(?:Could not find table|UndefinedTable).*trigger_cursors/i, output)
      assert_includes output, "Shutdown Scheduler"
      assert_includes output, "Shutdown Supervisor(async)"
      assert_includes output, "- Goodbye!"
      assert_no_queue_processes
    end
  end

  %i[USR1 USR2].each do |signal|
    test "combined async Puma processes a two-step Discord workflow after SIG#{signal}" do
      with_scheduler_database(broken_cursor: false) do |env, dir|
        env["SOLID_QUEUE_SUPERVISOR_MODE"] = "async"
        env["WEB_CONCURRENCY"] = "1" if signal == :USR1
        env["R3X_WORKFLOW_PATHS"] = Rails.root.join("test/fixtures/discord_restart").to_s

        Open3.popen2e(env, *puma_command(dir), pgroup: true) do |input, stream, child|
          input.close
          Timeout.timeout(30) do
            output = read_until(stream, /Reading inbox head/)
            Process.kill(signal, child.pid)
            output << read_until(stream, /Processed inbox message 101|ResumeLimitError/)

            assert_includes output, "Processed inbox message 101"
            assert_equal 1, SchedulerDatabase.with_connection { |db| db.select_value("SELECT COUNT(*) FROM solid_queue_processes WHERE kind = 'Scheduler'") }

            Process.kill(:INT, child.pid)
            output << stream.read

            assert_predicate child.value, :success?, output
            assert_equal 2, output.scan("Started Scheduler").size
            assert_includes output, "Started Supervisor(async)"
            assert_includes output, "Shutdown Scheduler"
            assert_includes output, "Shutdown Supervisor(async)"
          end
        ensure
          Process.kill(:KILL, -child.pid) if child.alive?
        end

        assert_no_queue_processes
      end
    end
  end

  private

  def read_until(stream, pattern)
    output = +""
    stream.each_line do |line|
      output << line
      return output if pattern.match?(line)
    end

    flunk "Process exited before #{pattern.inspect}\n#{output}"
  end

  def stop_during_poll(env, dir, mode, command, signal:, response:)
    env["DISCORD_BOT_TOKEN"] = "test"
    env["SOLID_QUEUE_SUPERVISOR_MODE"] = mode
    pack = File.join(dir, "inbox")
    Dir.mkdir(pack)
    File.write(File.join(pack, "workflow.rb"), <<~RUBY)
      require #{Rails.root.join("test/fixtures/discord_polling/inbox/workflow.rb").to_s.inspect}
      require "webmock"
      require "httpx/adapters/webmock"
      WebMock.enable!
      WebMock.disable_net_connect!
      WebMock.stub_request(:get, "https://discord.com/api/v10/channels/42/messages?limit=1").to_return do
        puts "Discord read started"
        raise LoadError, "Missing poll dependency" if STDIN.readline.chomp == "fail"
        { status: 200, headers: { "Content-Type" => "application/json" }, body: '[{"id":"123","channel_id":"42"}]' }
      end
      SolidQueue::Scheduler.before_shutdown(prepend: true) { puts "Scheduler is stopping" }
    RUBY
    env["R3X_WORKFLOW_PATHS"] = pack
    Open3.popen2e(env, *command, pgroup: true) do |input, stream, child|
      Timeout.timeout(30) do
        output = read_until(stream, /Discord read started/)
        Process.kill(signal, child.pid)
        output << read_until(stream, /Scheduler is stopping/)

        assert_nil child.join(0.5), "Scheduler exited with the Discord response still pending"
        input.puts response
        stream.each_line do |line|
          output << line
          flunk "Puma restarted after a fatal Discord error\n#{output}" if line.include?("Discord read started")
        end

        [output, child.value]
      end
    ensure
      Process.kill(:KILL, -child.pid) if child.alive?
    end
  end

  def with_scheduler_database(broken_cursor: true, standalone: false)
    Dir.mktmpdir do |dir|
      url, schema = scheduler_database
      env = {
        "RAILS_ENV"                      => "production",
        "RAILS_LOG_LEVEL"                => "info",
        "SECRET_KEY_BASE"                => "scheduler-test-secret",
        "R3X_SKIP_VAULT_ENV_LOAD"        => "true",
        "R3X_WORKFLOW_PATHS"             => Rails.root.join("test/fixtures/discord_polling").to_s,
        "DATABASE_URL"                   => nil,
        "R3X_DATABASE_URL"               => url,
        "R3X_DRY_RUN"                    => "true",
        "R3X_DISCORD_ALLOWED_AUTHOR_IDS" => "1",
        "DISCORD_BOT_TOKEN"              => "",
        "SOLID_QUEUE_CONFIG"             => standalone ? "config/queue.scheduler.yml" : "config/queue.yml",
        "SOLID_QUEUE_IN_PUMA"            => "true",
        "SOLID_QUEUE_ONLY_RECURRING"     => "false",
        "SOLID_QUEUE_RECURRING_SCHEDULE" => "config/recurring.yml",
        "SOLID_QUEUE_SKIP_RECURRING"     => "false",
        "SOLID_QUEUE_SUPERVISOR_MODE"    => "fork",
        "WEB_CONCURRENCY"                => "0",
      }
      prepare_database = "abort unless ActiveRecord::Base.connection.current_schema == #{schema.inspect}; "
      prepare_database << 'load Rails.root.join("db/schema.rb")'
      prepare_database += "; ActiveRecord::Base.connection.drop_table(:trigger_cursors)" if broken_cursor
      output, status = Open3.capture2e(env, "bin/rails", "runner", prepare_database)

      assert_predicate status, :success?, output
      yield env, dir
    ensure
      SchedulerDatabase.with_connection { |db| db.drop_schema(schema) } if schema
      SchedulerDatabase.remove_connection
    end
  end

  def scheduler_database
    schema = "discord_scheduler_#{SecureRandom.hex(8)}"
    url = URI.parse(ActiveRecord::Base.connection_db_config.url)
    url.query = [url.query, "schema_search_path=#{schema}"].compact.join("&")
    SchedulerDatabase.establish_connection(url.to_s)
    SchedulerDatabase.with_connection { |db| db.create_schema(schema) }
    [url.to_s, schema]
  end

  def puma_command(dir)
    ["bin/rails", "server", "-b", "127.0.0.1", "-p", "0", "-P", File.join(dir, "puma.pid")]
  end

  def assert_no_queue_processes
    assert_empty SchedulerDatabase.with_connection { |db| db.select_values("SELECT id FROM solid_queue_processes") }
  end

  def assert_discord_scheduler_failures(env, *command)
    output, status = Open3.capture2e(env, "timeout", "-k", "3", "30", *command)

    assert_equal 1, status.exitstatus, output
    assert_includes output, "Missing DISCORD_BOT_TOKEN"

    output, status = Open3.capture2e(env.merge("DISCORD_BOT_TOKEN" => "test"), "timeout", "-k", "3", "30", *command)

    assert_equal 1, status.exitstatus, output
    assert_includes output, "Fatal Discord polling error"
    assert_match(/(?:Could not find table|UndefinedTable).*trigger_cursors/i, output)
  end
end
