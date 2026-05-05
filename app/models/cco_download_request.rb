# app/models/cco_download_request.rb
#
# Tracks individual CCO image download jobs.
#
# Migration:
#   create_table :cco_download_requests do |t|
#     t.string  :file_id,          null: false
#     t.string  :file_name,        null: false
#     t.integer :file_size_bytes
#     t.string  :expected_md5
#     t.string  :expected_sha512
#     t.string  :platform
#     t.string  :version
#     t.string  :status,           default: "pending"
#     t.string  :local_path
#     t.integer :downloaded_bytes,  default: 0
#     t.integer :total_bytes,       default: 0
#     t.integer :progress_pct,      default: 0
#     t.string  :error_message
#     t.string  :sidekiq_job_id
#     t.datetime :started_at
#     t.datetime :completed_at
#     t.timestamps
#   end
#
class CcoDownloadRequest < ApplicationRecord
  STATUSES = %w[pending queued downloading completed failed cached].freeze
  validates :status, inclusion: { in: STATUSES }

  scope :recent, -> { order(created_at: :desc) }
  scope :active, -> { where(status: %w[pending queued downloading]) }

  def file_size_mb
    return nil unless file_size_bytes&.positive?
    (file_size_bytes / 1024.0 / 1024).round(1)
  end

  def downloaded_mb
    return 0 unless downloaded_bytes&.positive?
    (downloaded_bytes / 1024.0 / 1024).round(1)
  end

  def complete?
    %w[completed cached].include?(status)
  end

  def failed?
    status == "failed"
  end

  def in_progress?
    %w[queued downloading].include?(status)
  end

  def available_as_upgrade_source?
    complete? && local_path.present? && File.exist?(local_path)
  end

  def status_label
    {
      "pending"    => "Pending",
      "queued"     => "Queued",
      "downloading" => "Downloading #{progress_pct}%",
      "completed"  => "Ready",
      "cached"     => "Already Downloaded",
      "failed"     => "Failed"
    }.fetch(status, status)
  end
end
