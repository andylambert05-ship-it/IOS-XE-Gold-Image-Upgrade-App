# app/helpers/application_helper.rb
module ApplicationHelper

  # Navigation link with optional badge count
  def nav_link(label, path, badge: nil)
    active = current_page?(path) || request.path.start_with?(path.split("?").first)
    classes = [
      "flex items-center gap-1.5 px-3 py-1.5 rounded-md text-sm font-medium transition",
      active ? "bg-blue-700 text-white" : "text-blue-100 hover:bg-blue-800 hover:text-white"
    ].join(" ")

    link_to path, class: classes do
      concat label
      if badge && badge > 0
        concat content_tag(:span, badge.to_s,
                           class: "bg-red-500 text-white text-xs rounded-full px-1.5 py-0.5 min-w-[1.25rem] text-center leading-none")
      end
    end
  end

  # Stat card for dashboard
  def stat_card(label, value, color_class, path = nil)
    content = content_tag(:div, class: "bg-white rounded-xl border border-gray-200 shadow-sm p-4 text-center hover:shadow-md transition") do
      concat content_tag(:div, value.to_s, class: "text-3xl font-bold #{color_class}")
      concat content_tag(:div, label, class: "text-xs text-gray-500 mt-1")
    end
    path ? link_to(content, path) : content
  end

  # Status dot for jobs list
  def job_status_dot(status)
    color = {
      "pending"   => "bg-gray-400",
      "running"   => "bg-blue-500 animate-pulse",
      "completed" => "bg-green-500",
      "failed"    => "bg-red-500",
      "cancelled" => "bg-gray-300"
    }.fetch(status, "bg-gray-300")
    content_tag(:span, "", class: "inline-block w-2 h-2 rounded-full #{color} shrink-0 mt-1")
  end

  # Status badge for upgrade jobs
  def job_status_badge(status)
    classes = {
      "pending"   => "bg-gray-100 text-gray-600",
      "running"   => "bg-blue-100 text-blue-700",
      "completed" => "bg-green-100 text-green-700",
      "failed"    => "bg-red-100 text-red-700",
      "cancelled" => "bg-gray-100 text-gray-500"
    }.fetch(status, "bg-gray-100 text-gray-500")
    content_tag(:span, status.humanize, class: "badge #{classes}")
  end

  # Per-device upgrade status badge
  def upgrade_status_badge_class(status)
    {
      "pending"      => "bg-gray-100 text-gray-500",
      "queued"       => "bg-gray-200 text-gray-600",
      "running"      => "bg-blue-100 text-blue-700",
      "transferring" => "bg-purple-100 text-purple-700",
      "activating"   => "bg-orange-100 text-orange-700",
      "verifying"    => "bg-teal-100 text-teal-700",
      "completed"    => "bg-green-100 text-green-700",
      "failed"       => "bg-red-100 text-red-700",
      "skipped"      => "bg-gray-100 text-gray-400"
    }.fetch(status, "bg-gray-100 text-gray-500")
  end

  def site_status_class(site)
    # Could be extended to show per-site compliance color
    "unknown"
  end
end
