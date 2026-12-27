require "./spec_helper"

private def run(*commands, arguments = {} of String => String, **options) : JSON::Any
  client_for(UTCP::CLI.new(*commands, **options)).call("m.t", arguments)
end

private def script(command : String, timeout : Time::Span) : String
  UTCP::CLI::Script.new([UTCP::CLI::Command.new(command)], {} of String => JSON::Any)
    .run({"PATH" => ENV["PATH"]}, Path[Dir.current], timeout)
end

describe UTCP::CLI do
  it "keeps the directory and variables between commands" do
    run("cd /", "X=1", "echo $PWD $X").should eq("/ 1")
    run("cd UTCP_ARG_dir_UTCP_END", "pwd", arguments: {"dir" => "/usr"}).should eq("/usr")
  end

  it "returns chosen outputs, JSON and errors" do
    first = UTCP::CLI::Command.new("echo a # comment", true)
    run(first, "echo b", %(echo "$CMD_0_OUTPUT$CMD_1_OUTPUT")).should eq("a\nab")
    run(%(echo '{"a": [1]}')).should eq({"a" => [1]})
    run("echo oops >&2; false").should eq("oops")
    run(first, "exit 3", "echo b").should eq("a")
    run("echo $((").as_s.should contain("unexpected EOF")
    run("true").should eq("")
  end

  it "never lets arguments become code" do
    ["$(echo x)", "`id`", %("; echo x; "), "'; echo x; '", "a  b *", "\\", "ø\n-n"].each do |value|
      arguments = {"v" => value}
      run("printf %s UTCP_ARG_v_UTCP_END", arguments: arguments).should eq(value)
      run(%(printf %s "<UTCP_ARG_v_UTCP_END>"), arguments: arguments).should eq("<#{value}>")
      run("printf %s '<UTCP_ARG_v_UTCP_END>'", arguments: arguments).should eq("<#{value}>")
      run(%(printf %s \\"UTCP_ARG_v_UTCP_ENDø), arguments: arguments).should eq(%("#{value}ø))
    end
    run("echo UTCP_ARG_a_UTCP_END UTCP_ARG_b_UTCP_END", arguments: {"a" => 1, "b" => [true]}).should eq("1 [true]")
  end

  it "keeps arguments whole in nested commands" do
    arguments = {"v" => "a  b *"}
    [%(printf %s "$(printf '<%s>' UTCP_ARG_v_UTCP_END)"),
     %(printf %s "$(printf '<%s>' "UTCP_ARG_v_UTCP_END")"),
     %(printf %s "$(printf "<%s>" "$(printf %s 'UTCP_ARG_v_UTCP_END')")"),
     %(printf '<%s>' "$( (printf %s UTCP_ARG_v_UTCP_END) )"),
     %(# don't "\nprintf '<%s>' UTCP_ARG_v_UTCP_END),
     %(X=$((1 << (2)))\nprintf '<%s>' UTCP_ARG_v_UTCP_END),
     %(printf '<%s>' "${NONE:-UTCP_ARG_v_UTCP_END}"),
     %(printf '<%s>' "$(cat <<< UTCP_ARG_v_UTCP_END)")].each do |command|
      run(command, arguments: arguments).should eq("<a  b *>")
    end
  end

  it "refuses arguments where Bash would evaluate them" do
    ["echo $((UTCP_ARG_v_UTCP_END + 1))", "((X = UTCP_ARG_v_UTCP_END))", "echo $[UTCP_ARG_v_UTCP_END]", "echo `echo UTCP_ARG_v_UTCP_END`",
     %(echo "`echo "UTCP_ARG_v_UTCP_END"`"), "echo $'\\'UTCP_ARG_v_UTCP_END'", "cat <<E\nUTCP_ARG_v_UTCP_END\nE",
     %<echo "$(case a in a) echo UTCP_ARG_v_UTCP_END;; esac)">, "echo $(( (1) + $(echo UTCP_ARG_v_UTCP_END) ))"].each do |command|
      expect_raises(UTCP::ConfigurationError, "cannot be used") { run(command, arguments: {"v" => "a[$(echo x >&2)]"}) }
    end
  end

  it "requires every argument it uses" do
    expect_raises(UTCP::InvalidArguments, "Missing argument \"v\"") { run("echo UTCP_ARG_v_UTCP_END") }
    expect_raises(UTCP::InvalidArguments, "NUL") { run("echo UTCP_ARG_v_UTCP_END", arguments: {"v" => "a\0"}) }
  end

  it "hides the environment unless told otherwise" do
    ENV["UTCP_SPEC_SECRET"] = "s"
    run("echo ${UTCP_SPEC_SECRET-none} ${HOME:+home}").should eq("none home")
    run("echo ${UTCP_SPEC_SECRET-none} ${HOME-none}", inherit_env_vars: ["UTCP_SPEC_SECRET"]).should eq("s none")
    client = client_for(UTCP::CLI.new("echo $KEY", env_vars: {"KEY" => "${K}"}), variables: {"m_K" => "v"})
    client.call("m.t").should eq("v")
    client.required_variables("m.t").should eq(["m_K"])
  ensure
    ENV.delete("UTCP_SPEC_SECRET")
  end

  it "stops everything it started when time is up" do
    marker = "31.#{Random.rand(100_000..999_999)}"
    started = Time.instant
    expect_raises(UTCP::TransportError, "longer than") { script("sleep #{marker} | cat", 300.milliseconds) }
    (Time.instant - started).should be < 5.seconds
    sleep 200.milliseconds
    Process.run("pgrep", ["-f", "sleep #{marker}"]).success?.should be_false
  end

  it "does not wait for background processes" do
    started = Time.instant
    script("sleep 3 & echo a", 10.seconds).should eq("a\n")
    (Time.instant - started).should be < 2.seconds
  end

  it "limits the output" do
    expect_raises(UTCP::TransportError, "printed more") { script("yes", 60.seconds) }
  end

  it "discovers manuals, also below other output" do
    manual = UTCP::Manual.new([UTCP::Tool.new("hi", via: UTCP::CLI.new("echo $GREETING", env_vars: {"GREETING" => "hello"}))]).to_json
    file = File.tempfile("manual", &.puts(manual))
    ["", "echo banner; "].each do |banner|
      client = UTCP::Client.new
      client.register(UTCP::CLI.new("#{banner}cat #{file.path}"), name: "c")
      client.call("c.hi").should eq("hello")
    end
    file.delete
    expect_raises(UTCP::InvalidManual, "nope") { UTCP::Client.new.register(UTCP::CLI.new("echo nope")) }
  end

  it "reports unusable directories" do
    expect_raises(UTCP::TransportError, "Cannot run") { run("pwd", working_dir: "does/not/exist") }
    run("pwd", working_dir: "src").should eq(File.join(Dir.current, "src"))
  end
end
