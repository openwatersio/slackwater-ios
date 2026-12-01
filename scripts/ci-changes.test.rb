require "minitest/autorun"
require "tmpdir"
require_relative "ci-changes"

class CIChangesTest < Minitest::Test
  def test_pull_request_checks
    cases = {
      %w[docs/appstore-listing.json]                          => %w[false docs false 1],
      %w[THIRD-PARTY-NOTICES.md]                              => %w[false full false 1],
      %w[docs/current-charts.md tools/rotary-ratio.mjs]         => %w[false report false 1],
      %w[tools/gen-noaa-currents.mjs tools/rotary-ratio.test.mjs] => %w[true full false 1],
      %w[SlackwaterUITests/SettingsLayoutTests.swift]           => %w[true full false 0],
      %w[Slackwater/SlackWindowPreview.swift]                   => %w[true full false 0],
      %w[Slackwater/AboutView.swift]                            => %w[true full false 0],
      %w[Slackwater/Localizable.xcstrings]                      => %w[true full true 0],
      %w[Slackwater/AppShortcuts.xcstrings]                     => %w[true full false 0],
      %w[Slackwater/AlertLine.swift]                            => %w[true full false 1],
      %w[Slackwater/AppGroup.swift]                             => %w[true full true 1],
      %w[Slackwater/Resources/stations.tcdb]                    => %w[true full true 1],
      %w[Slackwater/Resources/slugs.json]                       => %w[true full false 1],
      %w[Slackwater/Assets.xcassets/Icon.imageset/icon.png]     => %w[true full true 1],
      %w[Slackwater/Assets.xcassets-other/Contents.json]        => %w[true full false 1],
      %w[SlackwaterWatchUITests/WatchUITests.swift docs/detail.md] => %w[false full true 1],
      %w[SlackwaterWatch/PlaceDetail.swift]                     => %w[true full true 1],
      %w[SlackwaterWatchWidgets/ComplicationViews.swift]         => %w[true full true 1],
      %w[.github/workflows/ci.yml]                              => %w[true full true 0],
      %w[scripts/ci-changes.rb]                                 => %w[true full true 0],
      %w[Slackwater.xcodeproj/project.xcproj]                   => %w[true full true 0],
      %w[unknown.txt]                                           => %w[true full true 0],
      []                                                       => %w[true full true 0],
    }
    cases.each do |paths, expected|
      outputs = CIChanges.classify(paths, "pull_request")
      assert_equal expected, outputs.values_at(:app, :data, :watch, :settings_smoke), paths.inspect
    end
  end

  def test_push_keeps_app_validation_and_all_locales
    %w[tools/rotary-ratio.mjs SlackwaterWatchUITests/WatchUITests.swift].each do |path|
      result = CIChanges.classify([path], "push")
      assert_equal %w[true full 0], result.values_at(:app, :data, :settings_smoke)
    end
    assert_equal "docs", CIChanges.classify(["docs/current-charts.md"], "push")[:data]
  end

  def git(*args)
    output, status = Open3.capture2e("git", *args)
    assert status.success?, output
    output.strip
  end

  def in_repo
    Dir.mktmpdir do |tmp|
      Dir.chdir(tmp) do
        git("init", "-q")
        git("config", "user.email", "ci@example.invalid")
        git("config", "user.name", "CI test")
        yield tmp
      end
    end
  end

  def test_pr_diffs_against_its_merge_parent_and_includes_both_renamed_paths
    in_repo do
      Dir.mkdir("Slackwater")
      File.write("Slackwater/AppGroup.swift", "import Foundation")
      git("add", "Slackwater/AppGroup.swift")
      git("commit", "-qm", "base")
      git("checkout", "-qb", "feature")
      Dir.mkdir("docs")
      git("mv", "Slackwater/AppGroup.swift", "docs/App.md")
      git("commit", "-qm", "rename")
      git("checkout", "-qb", "base", "HEAD^")
      File.write("base-only.txt", "base advanced")
      git("add", "base-only.txt")
      git("commit", "-qm", "advance base")
      git("merge", "-q", "--no-ff", "feature", "-m", "PR merge")

      paths = CIChanges.changed_paths("pull_request", nil)
      assert_equal %w[Slackwater/AppGroup.swift docs/App.md], paths.sort
      assert_equal %w[true true], CIChanges.classify(paths, "pull_request").values_at(:app, :watch)
    end
  end

  def test_push_fetches_its_missing_before_commit_in_a_shallow_checkout
    in_repo do |source|
      git("config", "uploadpack.allowFilter", "true")
      %w[base first second].each do |name|
        File.write(name, name)
        git("add", name)
        git("commit", "-qm", name)
      end
      before = git("rev-parse", "HEAD^^")
      Dir.mktmpdir do |checkout|
        git("clone", "-q", "--depth=2", "file://#{source}", checkout)
        Dir.chdir(checkout) do
          refute system("git", "cat-file", "-e", before + "^{commit}", err: File::NULL)
          assert_equal %w[first second], CIChanges.changed_paths("push", before).sort
          assert_empty CIChanges.changed_paths("push", "0" * 40)
        end
      end
    end
  end

  def test_unreadable_project_falls_back_to_all_checks
    in_repo do
      Dir.mkdir("scripts")
      File.write("scripts/ci-changes.rb", File.read(File.join(__dir__, "ci-changes.rb")))
      git("add", "scripts")
      git("commit", "-qm", "classifier only")
      Dir.mkdir("docs")
      File.write("docs/readme.md", "docs")
      git("add", "docs")
      git("commit", "-qm", "docs")
      output, status = Open3.capture2e({ "GITHUB_EVENT_NAME" => "pull_request", "GITHUB_OUTPUT" => "outputs" },
                                       RbConfig.ruby, "scripts/ci-changes.rb")
      assert status.success?, output
      assert_includes output, "::warning::"
      assert_equal %w[app=true data=full watch=true settings_smoke=0], File.readlines("outputs", chomp: true)
    end
  end
end
