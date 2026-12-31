require "yaml"
workflow = YAML.safe_load(File.read(File.expand_path("../.github/workflows/nightly.yml", __dir__)), aliases: true)
release = workflow.fetch("jobs").fetch("release")
checkouts = release.fetch("steps").select { |step| step["uses"]&.start_with?("actions/checkout@") }
raise "release validation must come from the trigger commit" unless checkouts.first.dig("with", "ref") == "${{ github.sha }}"
checkout = checkouts.last
raise "nightly must check out the selected green commit" unless checkout.dig("with", "ref") == "${{ needs.authorize.outputs.sha }}"
authorize = workflow.fetch("jobs").fetch("authorize")
raise "selection needs Actions read permission" unless authorize.dig("permissions", "actions") == "read"
raise "selection must export the commit to release" unless authorize.dig("outputs", "sha") == "${{ steps.select.outputs.sha }}"
raise "no candidate must skip release" unless release.fetch("if").include?("needs.authorize.outputs.sha != ''")
raise "nightly requires Actions read permission" unless release.dig("permissions", "actions") == "read"
raise "the built-in token should only read contents" unless release.dig("permissions", "contents") == "read"
build = release.fetch("steps").find { |step| step["id"] == "build" }
option = workflow.fetch("on", workflow[true]).dig("workflow_dispatch", "inputs", "stillwell")
raise "comparison must be opt-in" unless option&.values_at("type", "default") == ["boolean", false]
raise "ordinary uploads must omit the model input" unless build.dig("env", "STILLWELL_MODELS") == "${{ inputs.stillwell && secrets.STILLWELL_MODELS || '' }}"
comparison = workflow.fetch("jobs").fetch("comparison")
raise "comparison must use a separate runner" unless release["needs"].include?("comparison") && release["if"].include?("needs.comparison.result == 'success'")
raise "ordinary Nightly must skip comparison" unless comparison["if"].include?("inputs.stillwell") && release["if"].include?("!inputs.stillwell && needs.comparison.result == 'skipped'")
raise "never sign in comparison tests" if comparison.to_s.match?(/SIGNING_P12|ASC_KEY/)
raise "use the same runtime as hosted CI" unless comparison["steps"].last.dig("env", "SLACKWATER_SIM_OS") == YAML.safe_load(File.read(File.expand_path("../.github/workflows/ci.yml", __dir__)), aliases: true).dig("env", "CI_SIM_OS")
raise "the upload must use the built-in token" unless build&.dig("env", "GH_TOKEN") == "${{ github.token }}"
raise "the build job must not use the release token" if release.fetch("steps").any? { |step| step.fetch("env", {}).values.any? { |value| value.to_s.include?("NIGHTLY_RELEASE_TOKEN") } }
credential = authorize.fetch("steps").find { |step| step["name"] == "Check the Nightly release credential" }
raise "credential check must use the release token" unless credential&.dig("env", "GH_TOKEN") == "${{ secrets.NIGHTLY_RELEASE_TOKEN }}"
publish_job = workflow.fetch("jobs").fetch("publish")
raise "publishing must wait for a successful upload" unless publish_job.fetch("needs").include?("release") && publish_job.fetch("if").include?("needs.release.outputs.tag != ''")
notes_upload = release.fetch("steps").find { |step| step["name"] == "Save the Nightly release notes" }
notes_download = publish_job.fetch("steps").find { |step| step["uses"]&.start_with?("actions/download-artifact@") }
raise "notes must be stored under the uploaded build's tag" unless notes_upload&.dig("with", "name") == "nightly-release-notes-${{ steps.build.outputs.tag }}"
raise "publishing must use the recorded build's notes" unless notes_download&.dig("with", "name") == "nightly-release-notes-${{ needs.release.outputs.tag }}"
publish = publish_job.fetch("steps").find { |step| step["name"] == "Create the prerelease" }
raise "publishing must use the release token" unless publish&.dig("env", "GH_TOKEN") == "${{ secrets.NIGHTLY_RELEASE_TOKEN }}"
raise "publish must tag the selected commit" unless publish.dig("env", "NIGHTLY_SHA") == "${{ needs.authorize.outputs.sha }}"
wait = workflow.fetch("jobs").fetch("wait")
raise "waiting for App Store Connect must not hold a macOS runner" unless wait.fetch("runs-on").start_with?("ubuntu")
raise "waiting must follow a recorded upload" unless wait.fetch("needs").include?("release") && wait.fetch("if").include?("needs.release.outputs.tag != ''")
raise "publishing must wait for App Store Connect to accept the build" unless publish_job.fetch("needs").include?("wait")
[wait, publish_job].each do |job|
  prerequisites = ["!cancelled()", "needs.release.result == 'success'"]
  prerequisites << "needs.wait.result == 'success'" if job == publish_job
  prerequisites << "needs.release.outputs.tag != ''"
  prerequisites << "(github.triggering_actor == 'clarkbw' || github.triggering_actor == 'bkeepers')"
  raise "unexpected post-upload condition" unless job.fetch("if").split.join(" ") == prerequisites.join(" && ")
end
guard = wait.fetch("steps").first
raise "rerunning only the wait must refuse an overtaken upload" unless guard["if"] == "needs.release.outputs.attempt != github.run_attempt" && release.dig("outputs", "attempt") == "${{ github.run_attempt }}"
raise "the overtaken check needs Actions read permission" unless wait.dig("permissions", "actions") == "read"
wait_checkouts = wait.fetch("steps").select { |step| step["uses"]&.start_with?("actions/checkout@") }
raise "the wait script must come from the trigger commit" unless wait_checkouts.first.dig("with", "ref") == "${{ github.sha }}"
raise "What to Test notes must come from the uploaded commit" unless wait_checkouts.last.dig("with", "ref") == "${{ needs.authorize.outputs.sha }}"
raise "the wait job must not receive the signing identity" if wait.to_s.include?("SIGNING_P12")
raise "the wait job must not use the release token" if wait.to_s.include?("NIGHTLY_RELEASE_TOKEN")
%w[version build].each do |name|
  raise "release must export the uploaded #{name}" unless release.dig("outputs", name) == "${{ steps.build.outputs.#{name} }}"
end
raise "the wait needs time for processing, group assignment and retries" unless wait.fetch("timeout-minutes") >= 60

ci = YAML.safe_load(File.read(File.expand_path("../.github/workflows/ci.yml", __dir__)), aliases: true)
nightly_jobs = ci.fetch("jobs").select do |_, job|
  job.fetch("steps", []).any? { |step| step.fetch("run", "").include?("zsh scripts/nightly.test.sh") }
end
raise "nightly fixture must run on both macOS build paths" unless nightly_jobs.keys.sort == %w[build studio]
nightly_jobs.each do |name, job|
  raise "nightly fixture requires macOS plutil in #{name}" if job.fetch("runs-on").to_s.include?("ubuntu")
end
wait_jobs = ci.fetch("jobs").select do |_, job|
  job.fetch("steps", []).any? { |step| step.fetch("run", "").include?("bash scripts/nightly-wait.test.sh") }
end
raise "the wait script must be tested on Linux, where it runs" unless wait_jobs.values.any? { |job| job.fetch("runs-on").to_s.start_with?("ubuntu") }
# A new unit test must never mask a missing drawer scenario.
require "open3"
require "json"
Dir.chdir(File.expand_path("..", __dir__)) do
  cases = File.read("SlackwaterTests/StillwellDemoTests.swift").scan(/func (test\w+)\(/).flatten.map { |name| "StillwellDemoTests/#{name}()" }
  cases << "DetailLeadTests/testStillwellWeakDirectionUsesFullSpeedAndHidesSet()"
  drawer = %w[testFreeReading testDrawer testEvidence testScrubAndLink].map { |name| "StillwellDrawerTests/#{name}()" }
  cases.concat(drawer)
  verify = lambda do |ids|
    nodes = ids.map { |id| {nodeType: "Test Case", nodeIdentifier: id, result: "Passed"} }
    Open3.capture3("node", "scripts/stillwell.mjs", "verify-tests", stdin_data: JSON.generate(testNodes: nodes)).last.success?
  end
  raise "complete comparison result rejected" unless verify.call(cases)
  drawer.each do |id|
    raise "missing #{id} was accepted" if verify.call(cases - [id])
  end
  raise "unexpected test accepted" if verify.call(cases + ["StillwellDemoTests/testExtra()"])
end
puts "nightly workflow checks passed"
