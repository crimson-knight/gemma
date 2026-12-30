# frozen_string_literal: true

require "open3"
require "json"

module ReportFailedChecks
  TITLE = "Gemma scheduled or dispatched checks failed"

  def self.report_issue(repo, url)
    unless yield(repo, "--jq", ".has_issues").strip == "true"
      raise "Issues are disabled for this repository, so Gemma could not report #{url}."
    end
    # Pagination and an exact title avoid search indexing delays after a create.
    pages = yield("#{repo}/issues?state=open&per_page=100", "--paginate", "--slurp")
    issue = JSON.parse(pages).flatten.find { |entry| entry["title"] == TITLE && !entry.key?("pull_request") }
    endpoint = "#{repo}/issues"
    endpoint += "/#{issue.fetch('number')}" if issue
    yield(endpoint, "--method", issue ? "PATCH" : "POST", "-f", "title=#{TITLE}", "-f", "body=Latest failing run: #{url}")
  end
end

if $PROGRAM_NAME == __FILE__
  repo = ENV.fetch("GITHUB_REPOSITORY")
  url = "#{ENV.fetch('GITHUB_SERVER_URL')}/#{repo}/actions/runs/#{ENV.fetch('GITHUB_RUN_ID')}"
  begin
    ReportFailedChecks.report_issue("repos/#{repo}", url) do |*args|
      output, status = Open3.capture2("gh", "api", *args)
      raise "Failed to report #{url} through GitHub." unless status.success?

      output
    end
  rescue RuntimeError => error
    abort error.message
  end
end
