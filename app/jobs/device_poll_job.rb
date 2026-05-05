# app/jobs/device_poll_job.rb
#
# Polls a single device for its current IOS-XE version.
# Can be enqueued individually or via PollAllDevicesJob.
#
class DevicePollJob < ApplicationJob
  queue_as :polling
  sidekiq_options retry: 2

  def perform(device_id)
    device = Device.find_by(id: device_id)
    return unless device

    Rails.logger.info("[DevicePollJob] Polling #{device.hostname}")

    ssh    = IosXeSshService.new(device)
    result = ssh.poll_version

    if result[:success]
      device.sync_gold_version!
      device.reload

      new_status = device.compliant? ? "ok" : "outdated"

      device.update!(
        current_version: result[:version],
        status:          new_status,
        last_polled_at:  Time.current,
        last_poll_output: result[:raw_output]&.first(4000)
      )

      Rails.logger.info("[DevicePollJob] #{device.hostname}: #{result[:version]} (#{new_status})")
    else
      device.update!(status: "unreachable", last_polled_at: Time.current)
      Rails.logger.warn("[DevicePollJob] #{device.hostname} unreachable: #{result[:error]}")
    end

    # Broadcast update via Turbo Streams for live dashboard
    Turbo::StreamsChannel.broadcast_replace_to(
      "devices",
      target: "device_#{device.id}",
      partial: "devices/device_row",
      locals: { device: device }
    )
  rescue ActiveRecord::RecordNotFound
    # Device was deleted
  end
end

# app/jobs/poll_all_devices_job.rb
#
# Enqueues DevicePollJob for every device. Triggered on schedule or manually.
#
class PollAllDevicesJob < ApplicationJob
  queue_as :polling

  def perform(site: nil, platform: nil)
    scope = Device.all
    scope = scope.by_site(site)         if site.present?
    scope = scope.by_platform(platform) if platform.present?

    scope.find_each do |device|
      DevicePollJob.perform_later(device.id)
    end

    Rails.logger.info("[PollAllDevicesJob] Enqueued #{scope.count} devices")
  end
end

# app/jobs/device_upgrade_job.rb
#
# Runs the upgrade orchestrator for a single device in an upgrade job.
#
class DeviceUpgradeJob < ApplicationJob
  queue_as :upgrades
  sidekiq_options retry: 0  # Don't auto-retry upgrades

  def perform(upgrade_job_device_id)
    ujd = UpgradeJobDevice.find_by(id: upgrade_job_device_id)
    return unless ujd
    return if ujd.status == "skipped"

    # Check if parent job was cancelled
    if ujd.upgrade_job.status == "cancelled"
      ujd.update!(status: "skipped")
      return
    end

    ujd.update!(status: "queued", sidekiq_job_id: provider_job_id, started_at: Time.current)

    orchestrator = UpgradeOrchestratorService.new(ujd)
    orchestrator.run!
  rescue => e
    ujd&.update!(
      status:         "failed",
      failure_reason: e.message,
      completed_at:   Time.current
    )
    raise  # Re-raise so Sidekiq logs it
  end
end

# app/jobs/sync_gold_images_job.rb
#
# Syncs gold image data from Cisco API for all platforms.
#
class SyncGoldImagesJob < ApplicationJob
  queue_as :default

  def perform
    svc = CiscoSoftwareApiService.new

    unless svc.configured?
      Rails.logger.warn("[SyncGoldImagesJob] Cisco API not configured — seeding builtins")
      GoldImage.seed_builtins!
      return
    end

    results = svc.sync_all_gold_images!
    Rails.logger.info("[SyncGoldImagesJob] Done: #{results[:updated].count} updated, " \
                      "#{results[:failed].count} failed, #{results[:skipped].count} skipped")

    # After syncing gold versions, update device compliance status
    Device.find_each do |d|
      d.sync_gold_version!
      d.reload
      new_status = d.current_version.blank? ? d.status : (d.compliant? ? "ok" : "outdated")
      d.update_column(:status, new_status) if d.status != "unreachable"
    end
  end
end
