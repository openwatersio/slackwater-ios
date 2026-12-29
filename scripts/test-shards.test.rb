require "yaml"
require "json"

root = File.expand_path("..", __dir__)
workflow = YAML.safe_load(File.read("#{root}/.github/workflows/ci.yml"), aliases: true)
run_name = workflow.fetch("run-name")
raise "CI run name must preserve the PR marker and complete expression" unless run_name.include?("format('CI · PR \#{0}', github.event.number)") && run_name.end_with?("}}")
app = workflow.fetch("jobs").fetch("app")
shards = app.fetch("strategy").fetch("matrix").fetch("shard")
raise "keep the six release validation shards" unless shards.map { |s| s.fetch("name") } == %w[offline list transition detail premium rest]
raise "rest must remain a catch-all" if shards.last.key?("only")
# Nightly releases only commits whose every app job passed, so it must name every shard.
nightly = File.read("#{root}/scripts/nightly-validation.py")[/for shard in \(([^)]*)\)/, 1].to_s.scan(/"(\w+)"/).flatten
raise "nightly-validation.py requires shards #{nightly}, not the matrix's" unless nightly == shards.map { |s| s.fetch("name") }
selectors = shards.flat_map { |s| %w[only skip].flat_map { |key| s.fetch(key, "").split(",") } }

tests = JSON.parse(File.read("#{root}/TestPlans/Slackwater.xctestplan")).fetch("testTargets").flat_map do |entry|
  target = entry.fetch("target").fetch("name")
  # The suites use top-level classes and extensions, with their closing brace at column one.
  scopes = Dir.glob("#{root}/#{target}/*.swift").flat_map do |path|
    File.read(path).scan(/^(?:[\w@]+ +)*(?:class|extension) +(\w+)([^\n{]*)\{(.*?)^\}/m)
  end
  test_classes = scopes.select { |_, bases, _| bases.match?(/\A\s*:\s*(?:XCTestCase|ScreenshotTestCase|ShotWalk)\b/) }.map(&:first)
  scopes.flat_map do |klass, _, body|
    next [] unless test_classes.include?(klass)
    methods = body.scan(/^    (?:@\w+ +|(?:public|internal|override|final) +)*func (test\w+)\s*\(\s*\)/).flatten
    methods.map { |method| "#{target}/#{klass}/#{method}" }
  end
end
matches = ->(test, selector) { test == selector || test.start_with?("#{selector}/") }
selectors.uniq.each do |selector|
  raise "stale selector #{selector}" unless tests.any? { |test| matches.call(test, selector) }
end
# A class or method introduced tomorrow must still run exactly once.
(tests + ["SlackwaterUITests/NewTests/testNew", "SlackwaterUITests/SettingsLayoutTests/testNew",
          "SlackwaterUITests/PrintableTablesUITests/testNew"]).each do |test|
  owners = shards.select do |shard|
    only = shard.fetch("only", "").split(",")
    skip = shard.fetch("skip", "").split(",")
    (only.empty? || only.any? { |selector| matches.call(test, selector) }) &&
      skip.none? { |selector| matches.call(test, selector) }
  end
  raise "#{test} runs in #{owners.map { |s| s.fetch('name') }}" unless owners.size == 1
end
raise "hosted runners need one worker" unless app.fetch("steps").select { |s| s["env"]&.key?("SLACKWATER_WORKERS") }.all? { |s| s.fetch("env").fetch("SLACKWATER_WORKERS") == 1 }
raise "docs-only workflows must not cancel app validation" if workflow.key?("concurrency")

# The Studio path: one job per device on the self-hosted runners, named as
# Nightly's validator expects, and gated so exactly one path runs.
jobs = workflow.fetch("jobs")
studio = jobs.fetch("studio") { raise "missing the studio job" }
raise "studio must target the Studio's labels" unless studio.fetch("runs-on") == %w[self-hosted macOS studio]
devices_expr = studio.fetch("strategy").fetch("matrix").fetch("device")
raise "studio must pick devices the way app does" unless devices_expr == %q(${{ fromJSON(github.event_name == 'push' && '["iPhone", "iPad"]' || '["iPhone"]') }})
studio_devices = devices_expr.scan(/'(\[[^\]]*\])'/).flatten.flat_map { |list| JSON.parse(list) }.uniq
raise "studio devices are #{studio_devices}, not iPhone and iPad" unless studio_devices.sort == %w[iPad iPhone]
studio_jobs = File.read("#{root}/scripts/nightly-validation.py")[/^STUDIO_JOBS = frozenset\(\{([^}]*)\}\)/, 1].to_s.scan(/"([^"]+)"/).flatten
names = studio_devices.map { |device| studio.fetch("name").gsub("${{ matrix.device }}", device) }
raise "studio names #{names} are not nightly-validation.py's #{studio_jobs}" unless names.sort == studio_jobs.sort && !names.empty?
studio_env = studio.fetch("steps").flat_map { |s| (s["env"] || {}).keys } + (studio["env"] || {}).keys
# Steps can also set env through $GITHUB_ENV, so read their scripts too.
studio_runs = studio.fetch("steps").map { |s| s.fetch("run", "") }.join("\n")
%w[SLACKWATER_WORKERS SLACKWATER_NO_CLONE].each do |var|
  raise "studio must leave #{var} to scripts/test.sh" if studio_env.include?(var) || studio_runs.include?(var)
end
# Both paths widen the UI waits by the same factor, so a wait that passes on
# one cannot fail on the other for the scale alone (ci.yml says why 4).
hosted_scale = app.fetch("steps").map { |s| s.dig("env", "TEST_RUNNER_SLACKWATER_PERF_SCALE") }.compact.uniq
raise "expected one perf scale on the hosted app job, got #{hosted_scale}" unless hosted_scale.size == 1
# The Studio pins the runtime on every test.sh step too: a `name=` destination
# without an OS resolves to the newest runtime installed on the Mac, and the
# slot's device lives only on CI_SIM_OS (the first Studio run failed this way).
studio.fetch("steps").select { |s| s.fetch("run", "").include?("scripts/test.sh") }.tap do |steps|
  raise "expected the studio tests and rerun steps to run test.sh, got #{steps.size}" unless steps.size == 2
  steps.each do |s|
    raise "studio step #{s['id'] || s['name']} must set SLACKWATER_SIM_OS from CI_SIM_OS" unless s.dig("env", "SLACKWATER_SIM_OS") == "${{ env.CI_SIM_OS }}"
    raise "studio step #{s['id'] || s['name']} must run at the hosted perf scale #{hosted_scale.first}" unless s.dig("env", "TEST_RUNNER_SLACKWATER_PERF_SCALE") == hosted_scale.first
  end
end
# install.sh creates the Studio's simulators on CI_SIM_OS, the runtime the
# hosted app job tests on, and on its device types, copied by hand. Runtime:
# iOS-<CI_SIM_OS with the dot as a hyphen>. Device type: the matrix's device
# name with spaces as hyphens and parentheses dropped, plus a memory suffix
# (-12GB) where the simulator has one, which the device name never shows.
install_sh = File.read("#{root}/scripts/ci-runner/install.sh")
install_runtime = install_sh[/^runtime=com\.apple\.CoreSimulator\.SimRuntime\.(\S+)$/, 1]
sim_os = workflow.dig("env", "CI_SIM_OS").to_s
raise "the workflow must pin CI_SIM_OS as major.minor" unless sim_os.match?(/\A\d+\.\d+\z/)
raise "install.sh's runtime #{install_runtime} is not iOS #{sim_os}, the workflow's CI_SIM_OS" unless install_runtime == "iOS-#{sim_os.tr('.', '-')}"
# Every hosted step that boots or tests takes its runtime from CI_SIM_OS. A
# job-level env cannot read the env context, so each step sets it.
raise "the app job must not pin its own runtime" if app.fetch("env", {}).key?("SLACKWATER_SIM_OS")
app.fetch("steps").select { |s| s.fetch("run", "").match?(/SLACKWATER_SIM_OS|scripts\/test\.sh/) }.tap do |steps|
  raise "expected the warm-up, tests and rerun steps to use the runtime, got #{steps.size}" unless steps.size == 3
  steps.each do |s|
    raise "app step #{s['id'] || s['name'] || s['run'][0, 40]} must set SLACKWATER_SIM_OS from CI_SIM_OS" unless s.dig("env", "SLACKWATER_SIM_OS") == "${{ env.CI_SIM_OS }}"
  end
end
# The Studio's devices stay on the runtime install.sh made them on, so the
# step that names the slot's device fails unless it is on CI_SIM_OS. Run it
# against a stand-in xcrun listing devices on various runtimes.
name_step = studio.fetch("steps").find { |s| s["name"] == "Name the slot's device" } or raise "missing the studio step that names the slot's device"
name_run = name_step.fetch("run")
require "tmpdir"
runtime_key = ->(v) { "com.apple.CoreSimulator.SimRuntime.iOS-#{v}" }
device = ->(name, available = true) { { "name" => name, "udid" => "U-#{name}", "isAvailable" => available, "state" => "Shutdown" } }
runtime_cases = {
  "on CI_SIM_OS" => [{ runtime_key.call("27-0") => [device.call("SlackwaterCI-2-iPhone")], runtime_key.call("26-4") => [device.call("Other")] }, true],
  "on another runtime" => [{ runtime_key.call("26-4") => [device.call("SlackwaterCI-2-iPhone")] }, false],
  "unavailable on CI_SIM_OS" => [{ runtime_key.call("27-0") => [device.call("SlackwaterCI-2-iPhone", false)], runtime_key.call("26-4") => [device.call("SlackwaterCI-2-iPhone")] }, false],
  "on both runtimes" => [{ runtime_key.call("27-0") => [device.call("SlackwaterCI-2-iPhone")], runtime_key.call("26-4") => [device.call("SlackwaterCI-2-iPhone")] }, false],
  "missing" => [{ runtime_key.call("27-0") => [device.call("SlackwaterCI-1-iPhone")] }, false],
  "on a minor that only starts the same" => [{ runtime_key.call("27-01") => [device.call("SlackwaterCI-2-iPhone")] }, false],
}
Dir.mktmpdir do |dir|
  jq = %w[/usr/bin/jq /opt/homebrew/bin/jq /usr/local/bin/jq].find { |p| File.executable?(p) } or raise "the studio runtime check needs jq"
  File.symlink(jq, "#{dir}/jq")
  runtime_cases.each do |label, (devices, pass)|
    File.write("#{dir}/devices.json", JSON.generate("devices" => devices))
    File.write("#{dir}/xcrun", "#!/bin/sh\n[ \"$*\" = 'simctl list devices -j' ] || exit 64\ncat '#{dir}/devices.json'\n")
    File.chmod(0o755, "#{dir}/xcrun")
    File.write("#{dir}/env", "")
    env = { "PATH" => "#{dir}:/usr/bin:/bin", "CI_SIM_OS" => sim_os, "SLACKWATER_CI_SLOT" => "2", "DEVICE" => "iPhone",
            "GITHUB_ENV" => "#{dir}/env", "RUNNER_TEMP" => dir }
    out = IO.popen(env, ["/bin/bash", "-e", "-c", name_run], err: [:child, :out], &:read)
    ok = $?.success?
    raise "the studio runtime check #{pass ? 'refuses' : 'accepts'} a slot device #{label}: #{out}" unless ok == pass
    if pass
      raise "the studio runtime check must still name the device" unless File.read("#{dir}/env").include?("SLACKWATER_SIMS=SlackwaterCI-2-iPhone\n")
    else
      raise "the studio runtime refusal must name both runtimes and install.sh: #{out}" unless out.include?("not iOS-#{sim_os.tr('.', '-')}") && out.include?("on runtime '") && out.include?("scripts/ci-runner/install.sh")
      raise "a refused runtime must not name the device" if File.read("#{dir}/env").include?("SLACKWATER_SIMS")
    end
  end
end
hosted_devices = app.fetch("strategy").fetch("matrix").fetch("device").scan(/'(\[[^\]]*\])'/).flatten.flat_map { |list| JSON.parse(list) }.uniq
install_types = { "iPhone" => install_sh[/^iphone_type=com\.apple\.CoreSimulator\.SimDeviceType\.(\S+)$/, 1],
                  "iPad" => install_sh[/^ipad_type=com\.apple\.CoreSimulator\.SimDeviceType\.(\S+)$/, 1] }
raise "the hosted app job names #{hosted_devices}, not one iPhone and one iPad" unless hosted_devices.size == 2 && install_types.keys.all? { |kind| hosted_devices.one? { |d| d.start_with?("#{kind} ") } }
install_types.each do |kind, type|
  device = hosted_devices.find { |d| d.start_with?("#{kind} ") }
  derived = device.tr(" ", "-").delete("()")
  raise "install.sh's #{kind} type #{type.inspect} is not the hosted #{device.inspect} (#{derived})" unless type.to_s.match?(/\A#{Regexp.escape(derived)}(-\d+GB)?\z/)
end
# Both paths assert the same Xcode, the one the xcode-27 image carries. The
# pin is major.minor, and a patch release of it passes: an image moving from
# 27.1 to 27.1.1 must not fail every hosted job.
raise "the workflow must pin CI_XCODE_VERSION as major.minor" unless workflow.dig("env", "CI_XCODE_VERSION").to_s.match?(/\A\d+\.\d+\z/)
xcode_cases = { "Xcode 27.1" => true, "Xcode 27.1.1" => true, "Xcode 27.1.12" => true, "Xcode 27.10" => false,
                "Xcode 27.2" => false, "Xcode 27.1beta" => false, "Xcode 27.1." => false, "Xcode 2701" => false, "Xcode 27.1.1 " => false }
[["studio", studio], ["build", jobs.fetch("build")], ["watch", jobs.fetch("watch")]].each do |label, job|
  xcode_check = job.fetch("steps")[1].fetch("run", "")
  raise "#{label} must check xcodebuild -version right after checkout" unless job.fetch("steps")[0].fetch("uses", "").start_with?("actions/checkout@") && xcode_check.include?("xcodebuild -version") && xcode_check.include?("CI_XCODE_VERSION")
  # Run the step as a macOS run step does (bash -e), against a stand-in xcodebuild.
  require "tmpdir"
  Dir.mktmpdir do |dir|
    xcode_cases.each do |line, pass|
      File.write("#{dir}/xcodebuild", "#!/bin/sh\nprintf '%s\\nBuild version 1A1\\n' '#{line}'\n")
      File.chmod(0o755, "#{dir}/xcodebuild")
      ok = system({ "PATH" => "#{dir}:/usr/bin:/bin", "CI_XCODE_VERSION" => "27.1" }, "/bin/bash", "-e", "-c", xcode_check, out: File::NULL, err: File::NULL)
      raise "#{label}'s Xcode check #{pass ? 'refuses' : 'accepts'} #{line.inspect} against 27.1" unless ok == pass
    end
  end
end
warm_up = studio.fetch("steps").select { |s| s.fetch("run", "").include?("simctl bootstatus") }
raise "studio's warm-up must stop at 10 min, before a sick simulator holds the slot to the job cap" unless warm_up.size == 1 && warm_up.first["timeout-minutes"] == 10
raise "studio must clean its slot first and last" unless [studio.fetch("steps")[2], studio.fetch("steps").last].all? { |s| s.fetch("run", "").include?("cleanup-slot.sh") } && studio.fetch("steps").last["if"] == "always()"
# Between jobs the Studio runs install.sh's copies of the runner scripts, so
# every job compares them right after the first cleanup: a push to main with
# its checkout, a pull request with main's copies, which the runners hold.
drift = studio.fetch("steps")[3]
drift_run = drift.fetch("run", "")
raise "studio must check its installed runner scripts after the first cleanup" unless drift["name"] == "Installed runner scripts match the checkout" &&
  drift_run.include?('dirname "$ACTIONS_RUNNER_HOOK_JOB_STARTED"') && drift_run.include?("cmp -s - ") &&
  drift_run.include?("git fetch --depth 1 origin +refs/heads/main:refs/remotes/origin/main") && drift_run.include?('git show "origin/main:scripts/ci-runner/$script"') &&
  drift_run.include?('if [ "$EVENT" = push ]; then') && drift_run.include?('cat "scripts/ci-runner/$script"') &&
  drift.dig("env", "EVENT") == "${{ github.event_name }}" &&
  drift_run.include?("sh scripts/ci-runner/install.sh") && drift_run.include?('[ -z "${ACTIONS_RUNNER_HOOK_JOB_STARTED:-}" ]') &&
  %w[hook-job-started.sh cleanup-slot.sh reregister.sh].all? { |script| drift_run.include?(script) }
# build.if and studio.if must stay exact complements, or a run takes both
# paths or neither. An unquoted `true` compares a string output to a boolean
# and is never equal, so it would silently route every run hosted.
raise "studio must run exactly when route picks it" unless studio.fetch("if") == "needs.route.outputs.studio == 'true'"
raise "the hosted build must yield to the Studio" unless jobs.fetch("build").fetch("if") == "needs.changes.outputs.app == 'true' && needs.route.outputs.studio != 'true'"
# The route's trust rule must match scripts/ci-runner/hook-job-started.sh.
trusted = jobs.fetch("route").fetch("steps").first.fetch("env").fetch("TRUSTED")
raise "route must trust a push to main or a person's same-repository, non-Dependabot pull request" unless trusted == "${{ (github.event_name == 'push' && github.ref == 'refs/heads/main') || (github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name == github.repository && github.event.pull_request.user.type == 'User' && !startsWith(github.event.pull_request.head.ref, 'dependabot/')) }}"
watch = jobs.fetch("watch")
# One watch job serves both paths, so Required checks reads one result whichever runner took it.
raise "the watch job must take the Studio only when route picks it" unless (%w[changes route] - watch.fetch("needs")).empty? &&
  watch.fetch("runs-on") == %q(${{ fromJSON(needs.route.outputs.watch_studio == 'true' && '["self-hosted", "macOS", "studio"]' || '["xcode-27"]') }})
self_hosted = watch.fetch("steps").select { |s| s["if"].to_s.include?("runner.environment == 'self-hosted'") }
raise "the watch job must clean the Studio's slot before its devices and last" unless
  self_hosted.first == watch.fetch("steps")[2] && self_hosted.last == watch.fetch("steps").last &&
    [self_hosted.first, self_hosted.last].all? { |s| s.fetch("run").include?("cleanup-slot.sh") } && self_hosted.last["if"].start_with?("always() && ")
raise "the watch job must check the installed runner scripts as the studio job does" unless self_hosted[1].fetch("run") == drift_run && self_hosted[1].dig("env", "EVENT") == drift.dig("env", "EVENT")
watch_devices = watch.fetch("steps").find { |s| s["id"] == "devices" }.fetch("run")
# cleanup-slot.sh deletes devices with the slot's prefix, except the two install.sh made.
raise "the watch job's Studio devices must carry the slot's prefix and not install.sh's names" unless
  watch_devices.include?("slot=SlackwaterCI-$SLACKWATER_CI_SLOT\n") && watch_devices.scan(/simctl create "\$slot-(\w+)"/).flatten == %w[Watch WatchPhone]
watch_build = workflow.dig("env", "CI_WATCH_BUILD")
raise "install.sh must check for CI_WATCH_BUILD" unless watch_build && install_sh[/^watch_build=(\S+)$/, 1] == watch_build
raise "install.sh must check the runtime the watch job makes its watch on" unless
  watch_devices[/simctl create "\$slot-Watch" '[^']+' (\S+?)\)/, 1] == install_sh[/^watch_runtime=(\S+)$/, 1]
# The beta and the release of a runtime share an identifier, so run the step against each build.
Dir.mktmpdir do |dir|
  [[watch_build, true], ["24S5091f", false], ["", false]].each do |build, pass|
    File.write("#{dir}/xcrun", "#!/bin/sh\ncase $2 in\ncreate) echo \"udid-$3\" ;;\ngetenv) [ \"$*\" = 'simctl getenv udid-SlackwaterCI-2-Watch SIMULATOR_RUNTIME_BUILD_VERSION' ] && [ -n '#{build}' ] && echo '#{build}' ;;\nesac\n")
    File.chmod(0o755, "#{dir}/xcrun")
    File.write("#{dir}/output", "")
    env = { "PATH" => "#{dir}:/usr/bin:/bin", "RUNNER_ENVIRONMENT" => "self-hosted", "SLACKWATER_CI_SLOT" => "2",
            "CI_SIM_OS" => sim_os, "CI_WATCH_BUILD" => watch_build, "GITHUB_OUTPUT" => "#{dir}/output" }
    out = IO.popen(env, ["/bin/bash", "-e", "-c", watch_devices], err: [:child, :out], &:read)
    raise "the watch job #{pass ? 'refuses' : 'accepts'} watchOS build #{build.inspect}: #{out}" unless $?.success? == pass
    raise "a refused watchOS build must name the pin and reach no test: #{out}" unless pass || (out.include?("not #{watch_build}") && File.empty?("#{dir}/output"))
  end
end
route_run = jobs.fetch("route").fetch("steps").first.fetch("run")
Dir.mktmpdir do |dir|
  [["true", "on", "true", "true", "true", "true"], ["true", "on", "false", "true", "false", "true"],
   ["true", "on", "true", "false", "true", "false"], ["true", "off", "true", "true", "false", "false"],
   ["false", "on", "true", "true", "false", "false"]].each do |trusted_run, ci_studio, app_needed, watch_needed, *expected|
    File.write("#{dir}/output", "")
    env = { "TRUSTED" => trusted_run, "CI_STUDIO" => ci_studio, "APP_NEEDED" => app_needed, "WATCH_NEEDED" => watch_needed, "GITHUB_OUTPUT" => "#{dir}/output" }
    raise "the route step failed" unless system(env, "/bin/bash", "-e", "-c", route_run, out: File::NULL)
    outputs = File.readlines("#{dir}/output", chomp: true).to_h { |line| line.split("=", 2) }
    raise "route sent #{env.reject { |k, _| k == 'GITHUB_OUTPUT' }} to #{outputs}" unless outputs.values_at("studio", "watch_studio") == expected
  end
end
evidence = watch.fetch("steps").find { |step| step.dig("with", "name") == "watch-results" }
before_evidence = watch.fetch("steps").take_while { |step| step != evidence }
raise "leave time to upload watch diagnostics if setup or XCTest times out" unless
  before_evidence.sum { |step| step.fetch("timeout-minutes") } + 5 <= watch.fetch("timeout-minutes")
watch_tests = before_evidence.find { |step| step["id"] == "tests" }
watch_retry = before_evidence.last
crown_env = "TEST_RUNNER_SLACKWATER_WATCH_REAL_CROWN"
raise "watch tests and retries must exercise the Digital Crown" unless
  watch.dig("env", crown_env) == "1" &&
    [watch_tests, watch_retry].none? { |step| step.fetch("env", {}).key?(crown_env) }
scale_env = "TEST_RUNNER_SLACKWATER_PERF_SCALE"
raise "watch tests and retries must run at the hosted perf scale #{hosted_scale.first}" unless
  watch.dig("env", scale_env) == hosted_scale.first &&
    [watch_tests, watch_retry].none? { |step| step.fetch("env", {}).key?(scale_env) }
retry_if = "steps.tests.outputs.failed == 'true'"
raise "only a completed watch test failure can request recovery on the same device" unless
  watch_retry.fetch("if") == retry_if &&
    watch_retry.fetch("run").include?('python3 scripts/watch-retry.py "$WATCH_UDID"') &&
    watch_retry.dig("env", "WATCH_UDID") == watch_tests.dig("env", "WATCH_UDID")
raise "every failed or retried watch attempt must retain its own log and result bundle" unless
  evidence.fetch("if") == "failure() || cancelled() || #{retry_if}" &&
    (%w[build/watch.log build/watch.xcresult build/watch-retry.log build/watch-retry.xcresult] - evidence.dig("with", "path").split).empty?
Dir.mktmpdir do |dir|
  Dir.mkdir("#{dir}/scripts")
  File.write("#{dir}/xcodebuild", "#!/bin/sh\nexit 65\n")
  File.write("#{dir}/scripts/test-failures.sh", "#!/bin/sh\necho 'First watch run failed'\n")
  File.write("#{dir}/python3", "#!/bin/sh\n[ \"$*\" = 'scripts/watch-retry.py --check' ] && exit \"$ELIGIBILITY\"\nexit 64\n")
  File.chmod(0o755, "#{dir}/xcodebuild", "#{dir}/scripts/test-failures.sh", "#{dir}/python3")
  [["pull_request", 0, true], ["pull_request", 1, false], ["push", 0, true], ["push", 1, false]].each do |event, eligibility, expected|
    output = "#{dir}/output"
    File.write(output, "")
    env = { "GITHUB_EVENT_NAME" => event, "ELIGIBILITY" => eligibility.to_s, "WATCH_UDID" => "watch",
            "GITHUB_OUTPUT" => output, "GITHUB_STEP_SUMMARY" => "#{dir}/summary", "PATH" => "#{dir}:#{ENV['PATH']}" }
    ok = system(env, "/bin/bash", "-ec", watch_tests.fetch("run"), chdir: dir, out: File::NULL, err: File::NULL)
    raise "initial watch result mishandled #{event} with eligibility #{eligibility}" unless ok == expected &&
      File.read(output).include?("failed=true") == expected
  end
end

required = jobs.fetch("required")
raise "Required checks must evaluate all selected lanes" unless required.fetch("if") == "always()" &&
  (%w[changes route studio build app watch] - required.fetch("needs")).empty?
gate = required.fetch("steps").find { |step| step["name"] == "Verify required jobs" }
raise "Required checks must read the watch selection and job result" unless
  gate.dig("env", "WATCH_NEEDED") == "${{ needs.changes.outputs.watch }}" && gate.dig("env", "WATCH_RESULT") == "${{ needs.watch.result }}"
checks = { "CHANGES" => "success", "DATA" => "success", "FEEDBACK" => "success", "LOCKFILE" => "success", "APP_NEEDED" => "false" }
[["true", "success", true], ["true", "failure", false], ["true", "cancelled", false],
 ["true", "skipped", false], ["false", "skipped", true]].each do |needed, result, expected|
  env = checks.merge("WATCH_NEEDED" => needed, "WATCH_RESULT" => result)
  ok = system(env, "/bin/bash", "-e", "-c", gate.fetch("run"), out: File::NULL, err: File::NULL)
  raise "Required checks returned #{ok} for WATCH_NEEDED=#{needed}, WATCH_RESULT=#{result}" unless ok == expected
end

%w[build app studio].each do |job|
  raise "cancel only obsolete PR validation" unless workflow.fetch("jobs").fetch(job).dig("concurrency", "cancel-in-progress") == "${{ github.event_name == 'pull_request' }}"
end
# Main attempts must not share pending slots; PR attempts must share them.
run_or_ref = "${{ github.event_name == 'push' && github.run_id || github.ref }}"
%w[build app studio].each do |job|
  template = workflow.fetch("jobs").fetch(job).dig("concurrency", "group")
  # The Studio's iPhone job shares the hosted build's group. A PR push that
  # switches to hosted cancels the old Studio job; one that switches to the
  # Studio cancels the old hosted build only while it is pending or running,
  # since its shards then sit in ci-app-* groups and run to the end.
  expected = "ci-#{job == 'studio' ? 'build' : job}-#{run_or_ref}"
  expected += "-${{ matrix.shard.name }}-${{ matrix.device }}" if job == "app"
  expected += "${{ matrix.device == 'iPad' && '-ipad' || '' }}" if job == "studio"
  raise "main #{job} groups must be unique per run" unless template == expected
  group = ->(event, run, ref) { template.sub(run_or_ref, event == "push" ? run.to_s : ref) }
  raise "main attempts share a pending slot" if group.call("push", 1, "refs/heads/main") == group.call("push", 2, "refs/heads/main")
  raise "obsolete PR attempts cannot cancel" unless group.call("pull_request", 1, "refs/pull/1/merge") == group.call("pull_request", 2, "refs/pull/1/merge")
  raise "unrelated PRs share a slot" if group.call("pull_request", 1, "refs/pull/1/merge") == group.call("pull_request", 2, "refs/pull/2/merge")
end
puts "main groups preserve pending siblings; PR groups cancel obsolete attempts"
puts "#{tests.size} test methods run exactly once across six shards; new classes and split-class methods reach rest"
