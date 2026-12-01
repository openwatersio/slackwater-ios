# Choose the checks for the immutable revision checked out by CI.
require "open3"
require "yaml"

module CIChanges
  FULL = { app: "true", data: "full", watch: "true", settings_smoke: "0" }.freeze
  REPORT = %w[tools/rotary-ratio.mjs tools/rotary-ratio.test.mjs].freeze
  WATCH_TARGETS = %w[SlackwaterWatch/ SlackwaterWatchWidgets/ SlackwaterWatchUITests/].freeze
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
    status.success? ? names.b.split("\0") : []
  end

  def self.watch_members(files, parent = "")
    files.flat_map do |file|
      path = [parent, file["path"]].compact.reject(&:empty?).join("/")
      phases = file.fetch("target-membership", []).map { |m| m.is_a?(Hash) ? m.fetch("build-phase") : m }
      watch = phases.any? { |phase| phase.start_with?(*WATCH_TARGETS) }
      (watch ? [path] : []) + watch_members(file.fetch("children", []), path)
    end
  end

  def self.classify(paths, event)
    return FULL if paths.empty?

    non_docs = paths.reject { |p| p.start_with?("docs/") }
    app_inputs = non_docs.reject { |p| !p.include?("/") && (p.end_with?(".md") || p == ".cla.json") }
    return FULL if app_inputs.any? { |p| !p.include?("/") && p != "Slackwater.storekit" }

    pr = event == "pull_request"
    report_only = pr && !non_docs.empty? && (non_docs - REPORT).empty?
    watch_tests_only = pr && app_inputs.all? { |p| p.start_with?("SlackwaterWatchUITests/") }
    routing = paths.any? { |p| p.start_with?("Slackwater.xcodeproj/") } ||
      !(paths & %w[.github/workflows/ci.yml scripts/ci-changes.rb]).empty?
    # Xcode's project file permits trailing commas. Its file groups carry relative
    # paths, including folder resources whose contents have no individual membership.
    members = watch_members(YAML.safe_load(File.read(PROJECT)).fetch("files"))
    raise KeyError, "missing watch target memberships" if members.empty?
    watch = routing || paths.any? do |p|
      p.start_with?(*WATCH_TARGETS) || members.any? { |m| p == m || p.start_with?(m + "/") }
    end
    settings = routing || paths.any? do |p|
      File.basename(p).include?("Settings") ||
        p.end_with?(".xcstrings", "/AboutView.swift", "/SlackWindowPreview.swift", "/ScreenshotTestCase.swift") ||
        p.start_with?("scripts/localization", "TestPlans/") || p == "scripts/test.sh"
    end
    data = if non_docs.empty?
             "docs"
           elsif report_only
             "report"
           else
             "full"
           end
    { app: (!app_inputs.empty? && !report_only && !watch_tests_only).to_s,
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
