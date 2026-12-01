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
raise "release needs time for archive/upload plus processing, group waits and retries" unless release.fetch("timeout-minutes") >= 90

ci = YAML.safe_load(File.read(File.expand_path("../.github/workflows/ci.yml", __dir__)), aliases: true)
nightly_jobs = ci.fetch("jobs").select do |_, job|
  job.fetch("steps", []).any? { |step| step.fetch("run", "").include?("zsh scripts/nightly.test.sh") }
end
raise "nightly fixture must run on both macOS build paths" unless nightly_jobs.keys.sort == %w[build studio]
nightly_jobs.each do |name, job|
  raise "nightly fixture requires macOS plutil in #{name}" if job.fetch("runs-on").to_s.include?("ubuntu")
end
puts "nightly workflow checks passed"
