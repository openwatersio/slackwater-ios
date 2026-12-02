# Choose the checks for the immutable revision checked out by CI.
require "open3"
require "yaml"

module CIChanges
  FULL = { app: "true", data: "full", watch: "true", settings_smoke: "0" }.freeze
  ROOT_DOCS = %w[.cla.json AGENTS.md CLA.md CLAUDE.md CODE_OF_CONDUCT.md CONTRIBUTING.md LICENSE.md README.md SECURITY.md].freeze
  REPORT = %w[tools/rotary-ratio.mjs tools/rotary-ratio.test.mjs].freeze
  WATCH_TARGETS = %w[SlackwaterWatch/ SlackwaterWatchWidgets/ SlackwaterWatchUITests/].freeze
  # checkSettings opens the station list gear, reads the Premium rows and preview, then visits About.
  SETTINGS_WALK = %w[
    Slackwater/StationListView.swift Slackwater/SettingsView.swift Slackwater/SettingsPlatform.swift
    Slackwater/PremiumFeature.swift Slackwater/SlackWindowPreview.swift Slackwater/AboutView.swift
    Slackwater/Palette.swift SlackwaterUITests/SettingsLayoutTests.swift SlackwaterUITests/ScreenshotTestCase.swift
  ].freeze
  PROJECT = File.expand_path("../Slackwater.xcodeproj/project.xcproj", __dir__)

  def self.changed_paths(event, before)
    case event
    when "pull_request"
      # The merge commit's first parent is the base that was actually tested, including on reruns.
      base = "HEAD^1"
    when "push"
      return [] unless before&.match?(/\A[0-9a-f]{40}\z/) && before != "0" * 40
      base = before
      unless system("git", "cat-file", "-e", "#{base}^{commit}", err: File::NULL)
        return [] unless system("git", "fetch", "--no-tags", "--depth=1", "--filter=blob:none", "origin", base)
      end
    else
      return []
    end
    # Both sides of renames matter. Tree-only comparisons also keep map blobs out of the sparse checkout.
    names, status = Open3.capture2("git", "diff", "--no-renames", "--name-only", "-z", base, "HEAD", "--")
    return [] unless status.success? && names.force_encoding(Encoding::UTF_8).valid_encoding?
    names.split("\0")
  end

  def self.watch_members(files, parent = "", members = {})
    files.each do |file|
      path = [parent, file["path"]].compact.reject(&:empty?).join("/")
      phases = file.fetch("target-membership", []).map { |m| m.is_a?(Hash) ? m.fetch("build-phase") : m }
      watch = phases.select { |phase| phase.start_with?(*WATCH_TARGETS) }
      members[path] = watch unless watch.empty?
      watch_members(file.fetch("children", []), path, members)
    end
    members
  end

  def self.classify(paths, event)
    return FULL if paths.empty?

    # THIRD-PARTY-NOTICES.md is an input to the phone and data attribution tests.
    inputs = paths.reject { |p| p.start_with?("docs/") || ROOT_DOCS.include?(p) }
    # Nightly can archive any successful main app run, including one after a watch regression.
    return FULL if event == "push" && !inputs.empty?
    root_inputs = inputs.reject { |p| p.include?("/") }
    return FULL unless (root_inputs - %w[Slackwater.storekit THIRD-PARTY-NOTICES.md]).empty?

    pr = event == "pull_request"
    report_only = pr && !inputs.empty? && (inputs - REPORT).empty?
    routing = paths.any? { |p| p.start_with?("Slackwater.xcodeproj/") } ||
      !(paths & %w[.github/workflows/ci.yml .github/workflows/actions.lock scripts/ci-changes.rb]).empty?
    # Xcode's project file permits trailing commas. Its file groups carry relative
    # paths, including folder resources whose contents have no individual membership.
    members = watch_members(YAML.safe_load(File.read(PROJECT)).fetch("files"))
    raise KeyError, "missing watch target memberships" if members.empty?
    # ProjectTests on the phone catches watch test files missing from the test bundle.
    watch_tests_only = pr && inputs.all? do |p|
      p.start_with?("SlackwaterWatchUITests/") && members.fetch(p, []).include?("SlackwaterWatchUITests/compile-sources")
    end
    watch = routing || !(inputs & %w[scripts/watch-retry.py scripts/test-failures.sh]).empty? || inputs.any? do |p|
      p.start_with?(*WATCH_TARGETS) || members.each_key.any? { |m| p == m || p.start_with?(m + "/") }
    end
    settings = routing || !(paths & SETTINGS_WALK).empty? || paths.any? do |p|
      p.end_with?(".xcstrings") || p.start_with?("scripts/localization", "TestPlans/") || p == "scripts/test.sh"
    end
    data = if inputs.empty?
             "docs"
           elsif report_only
             "report"
           else
             "full"
           end
    { app: (!inputs.empty? && !report_only && !watch_tests_only).to_s,
      data: data, watch: watch.to_s, settings_smoke: pr && !settings ? "1" : "0" }
  end
end

if __FILE__ == $PROGRAM_NAME
  begin
    event = ENV.fetch("GITHUB_EVENT_NAME")
    paths = CIChanges.changed_paths(event, ENV["BEFORE"])
    warn "::warning::No usable changed paths; running full validation" if paths.empty?
    outputs = CIChanges.classify(paths, event)
  rescue SystemCallError, Psych::Exception, KeyError, TypeError, NoMethodError => e
    warn "::warning::Could not classify changes (#{e.class}); running full validation"
    outputs = CIChanges::FULL
  end
  File.open(ENV.fetch("GITHUB_OUTPUT"), "a") do |out|
    outputs.each { |key, value| out.puts "#{key}=#{value}" }
  end
  puts outputs.inspect
end
