# app/jobs/cco_image_download_job.rb
#
# Downloads an IOS-XE image from Cisco CCO in the background.
# Broadcasts progress via Action Cable / Turbo Streams.
#
class CcoImageDownloadJob < ApplicationJob
  queue_as :downloads
  sidekiq_options retry: 1

  def perform(download_request_id)
    req = CcoDownloadRequest.find_by(id: download_request_id)
    return unless req

    req.update!(status: "downloading", started_at: Time.current)
    broadcast_status(req)

    svc = CiscoCcoDownloadService.new

    result = svc.download_image(
      file_id:      req.file_id,
      file_name:    req.file_name,
      expected_md5: req.expected_md5
    ) do |progress|
      # Update progress every 2% to avoid DB hammering
      if (progress[:pct] % 2).zero? || progress[:pct] >= 99
        req.update_columns(
          downloaded_bytes: progress[:downloaded_bytes],
          total_bytes:      progress[:total_bytes],
          progress_pct:     progress[:pct]
        )
        broadcast_status(req)
      end
    end

    if result[:success]
      req.update!(
        status:          result[:cached] ? "cached" : "completed",
        local_path:      result[:path],
        completed_at:    Time.current,
        progress_pct:    100
      )
      AuditLog.record(
        action: "image_downloaded",
        detail: "#{req.file_name} (#{(File.size(result[:path]) / 1024.0 / 1024).round(1)} MB)"
      )
    else
      req.update!(status: "failed", error_message: result[:error])
    end

    broadcast_status(req)
  rescue => e
    req&.update!(status: "failed", error_message: e.message)
    Rails.logger.error("[CcoImageDownloadJob] #{e.class}: #{e.message}")
    raise
  end

  private

  def broadcast_status(req)
    Turbo::StreamsChannel.broadcast_replace_to(
      "download_#{req.id}",
      target: "download_request_#{req.id}",
      partial: "software/download_status",
      locals: { request: req }
    )
  rescue
    # Turbo broadcast is best-effort
  end
end
