namespace :growth do
  desc "Show how many signups reach each stage up to payment: growth:funnel[days] (default 30, 0 for all time)"
  task :funnel, [ :days ] => :environment do |_, args|
    days = Integer(args[:days] || 30)
    funnel = SignupFunnel.new(since: days.positive? ? days.days.ago : nil)
    rows = { "All signups" => funnel.totals }.merge(funnel.by_path)

    puts days.positive? ? "Signups in the last #{days} days" : "All signups"
    puts format("%-40s" + "%17s" * SignupFunnel::STAGES.size, "Signed up from", *SignupFunnel::STAGES.map { |s| s.to_s.humanize })
    rows.each do |path, counts|
      puts format("%-40s" + "%17d" * SignupFunnel::STAGES.size, path.truncate(40), *counts.values_at(*SignupFunnel::STAGES))
    end
  end
end
