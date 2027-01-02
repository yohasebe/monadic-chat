# frozen_string_literal: true

require "spec_helper"
require "rake"

# The heading `rake update_version` gives the top entry of the CHANGELOG.
RSpec.describe "changelog_for_version (rakelib/version.rake)" do
  before(:all) do
    @task = Object.new
    source = File.read(File.expand_path("../../../../../../rakelib/version.rake", __dir__))
    @task.instance_eval(source[/^def changelog_for_version.*?^end$/m])
  end

  def updated(content, month: "May, 2030", released: true)
    @task.changelog_for_version(content, "1.0.0", "1.1.0", month, from_released: released).first
  end

  it "dates the new version's entry when it was written in an earlier month" do
    expect(updated("- [April, 2030] 1.1.0\n  - New\n")).to eq("- [May, 2030] 1.1.0\n  - New\n")
  end

  it "leaves an entry that is right as it is" do
    content = "- [May, 2030] 1.1.0\n  - New\n"
    expect(updated(content)).to eq(content)
  end

  it "renames this month's entry of an unreleased version" do
    expect(updated("- [May, 2030] 1.0.0\n  - New\n", released: false)).to eq("- [May, 2030] 1.1.0\n  - New\n")
  end

  it "keeps a released version's entry, and one that only begins like the new version" do
    %w[1.0.0 1.1.0-beta.1].each do |version|
      content = "- [May, 2030] #{version}\n  - New\n"
      expect(updated(content)).to eq("- [May, 2030] 1.1.0\n\n#{content}")
    end
  end
end
