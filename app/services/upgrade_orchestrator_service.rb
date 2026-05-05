# app/services/upgrade_orchestrator_service.rb
#
# Orchestrates the full IOS-XE upgrade workflow for a single device
# within an UpgradeJob. Called by the DeviceUpgradeJob background job.
#
class UpgradeOrchestratorService
  STAGES = %w[
    preflight
    transfer
    verify_transfer
    install
    reload
    wait_online
    verify_version
    cleanup
  ].freeze

  attr_reader :upgrade_job_device, :upgrade_job, :device, :log_buffer

  def initialize(upgrade_job_device)
    @upgrade_job_device = upgrade_job_device
    @upgrade_job        = upgrade_job_device.upgrade_job
    @device             = upgrade_job_device.device
    @log_buffer         = []
    @ssh                = IosXeSshService.new(device, logger: upgrade_logger)
  end

  def run!
    log "=== Starting upgrade: #{device.name} (#{device.hostname}) ==="
    log "    Target: #{upgrade_job.target_version}"
    log "    Method: #{upgrade_job.upgrade_method}"

    update_status("running")

    STAGES.each do |stage|
      log "\n--- Stage: #{stage.upcase} ---"
      result = send("stage_#{stage}")

      unless result[:success]
        fail_upgrade!(stage, result[:error] || "Unknown error in stage #{stage}")
        return false
      end

      log "    ✓ #{stage} completed"
    end

    complete_upgrade!
    true
  rescue => e
    fail_upgrade!("unexpected", e.message)
    Rails.logger.error("[UpgradeOrchestrator] #{e.class}: #{e.message}\n#{e.backtrace.first(5).join("\n")}")
    false
  end

  private

  # ------------------------------------------------------------------
  # STAGE: preflight — check version, confirm not already at target
  # ------------------------------------------------------------------
  def stage_preflight
    result = @ssh.poll_version
    unless result[:success]
      return { success: false, error: "Cannot reach device: #{result[:error]}" }
    end

    pre_version = result[:version]
    log "    Current version: #{pre_version}"
    upgrade_job_device.update!(pre_version: pre_version)

    if pre_version.strip == upgrade_job.target_version.strip
      return { success: false, error: "Device already at target version #{pre_version}" }
    end

    # Check free space (warn if < 1 GB)
    df_result = @ssh.show_bootflash
    if df_result[:success]
      free_match = df_result[:output].match(/(\d+)\s+bytes\s+available/i)
      if free_match
        free_bytes = free_match[1].to_i
        log "    Bootflash free: #{(free_bytes / 1024.0 / 1024 / 1024).round(2)} GB"
        if free_bytes < 1_073_741_824 # 1 GB
          log "    WARNING: Less than 1 GB free on bootflash!"
        end
      end
    end

    { success: true }
  end

  # ------------------------------------------------------------------
  # STAGE: transfer — SCP image to device
  # ------------------------------------------------------------------
  def stage_transfer
    update_status("transferring")
    image_path     = upgrade_job.image_source
    image_filename = File.basename(image_path)

    unless File.exist?(image_path)
      return { success: false, error: "Image file not found: #{image_path}" }
    end

    log "    Image: #{image_filename} (#{(File.size(image_path) / 1024.0 / 1024).round(1)} MB)"

    result = @ssh.transfer_image(image_path, image_filename)
    return result unless result[:success]

    @image_filename = image_filename
    { success: true }
  end

  # ------------------------------------------------------------------
  # STAGE: verify_transfer — MD5 hash check
  # ------------------------------------------------------------------
  def stage_verify_transfer
    image_path = upgrade_job.image_source
    image_filename = File.basename(image_path)

    # Compute local MD5
    local_md5 = Digest::MD5.file(image_path).hexdigest
    log "    Local MD5:  #{local_md5}"

    result = @ssh.verify_image_md5(image_filename, local_md5)
    unless result[:success]
      return { success: false, error: result[:error] }
    end

    log "    Device MD5: #{result[:device_md5]}"
    unless result[:match]
      return { success: false, error: "MD5 mismatch! Transfer may be corrupt." }
    end

    log "    MD5 verified ✓"
    { success: true }
  end

  # ------------------------------------------------------------------
  # STAGE: install — run install add/activate/commit
  # ------------------------------------------------------------------
  def stage_install
    update_status("activating")
    image_filename = File.basename(upgrade_job.image_source)

    result = if upgrade_job.upgrade_method == "install"
               @ssh.install_one_shot(image_filename)
             else
               # Bundle mode — set boot variable
               @ssh.run_show("boot system flash bootflash:#{image_filename}")
             end

    result
  end

  # ------------------------------------------------------------------
  # STAGE: reload — initiate device reload
  # ------------------------------------------------------------------
  def stage_reload
    return { success: true } unless upgrade_job.reload_device?

    log "    Sending reload command..."
    @ssh.reload!(save_config: true)
    # Even if SSH drops, that's expected behavior on reload
    { success: true }
  end

  # ------------------------------------------------------------------
  # STAGE: wait_online — poll until device responds
  # ------------------------------------------------------------------
  def stage_wait_online
    return { success: true } unless upgrade_job.reload_device?

    update_status("reloading")
    # Re-initialize SSH service after reload
    @ssh = IosXeSshService.new(device, logger: upgrade_logger)
    @ssh.wait_for_reload(timeout: 900, interval: 30)
  end

  # ------------------------------------------------------------------
  # STAGE: verify_version — confirm new version is active
  # ------------------------------------------------------------------
  def stage_verify_version
    return { success: true } unless upgrade_job.verify_after?

    update_status("verifying")
    result = @ssh.poll_version
    unless result[:success]
      return { success: false, error: "Cannot poll version after upgrade: #{result[:error]}" }
    end

    post_version = result[:version]
    log "    Post-upgrade version: #{post_version}"
    upgrade_job_device.update!(post_version: post_version)

    if post_version.strip == upgrade_job.target_version.strip
      log "    Version verified ✓"
      # Update device current_version
      device.update!(current_version: post_version, last_polled_at: Time.current)
      { success: true }
    else
      { success: false, error: "Version mismatch: expected #{upgrade_job.target_version}, got #{post_version}" }
    end
  end

  # ------------------------------------------------------------------
  # STAGE: cleanup — remove old image if desired
  # ------------------------------------------------------------------
  def stage_cleanup
    # Optionally delete old images — for now, just run install clean
    @ssh.run_show("install remove inactive")
    log "    Old packages cleaned"
    { success: true }
  end

  # ------------------------------------------------------------------
  # Helpers
  # ------------------------------------------------------------------
  def update_status(status)
    upgrade_job_device.update!(status: status)
  end

  def log(msg)
    @log_buffer << msg
    upgrade_job_device.append_log(msg)
    Rails.logger.info("[Upgrade][#{device.hostname}] #{msg}")
  end

  def fail_upgrade!(stage, error)
    msg = "FAILED at stage '#{stage}': #{error}"
    log msg
    upgrade_job_device.update!(
      status:         "failed",
      failure_reason: "#{stage}: #{error}",
      completed_at:   Time.current
    )
    upgrade_job.increment!(:failed_devices)
    AuditLog.record(
      action:      "upgrade_failed",
      device:      device,
      upgrade_job: upgrade_job,
      detail:      msg,
      result:      "failure"
    )
  end

  def complete_upgrade!
    upgrade_job_device.update!(
      status:       "completed",
      completed_at: Time.current
    )
    upgrade_job.with_lock do
      upgrade_job.increment!(:completed_devices)
      if upgrade_job.completed_devices + upgrade_job.failed_devices >= upgrade_job.total_devices
        upgrade_job.update!(status: "completed", completed_at: Time.current)
      end
    end
    AuditLog.record(
      action:      "upgrade_completed",
      device:      device,
      upgrade_job: upgrade_job,
      detail:      "#{upgrade_job_device.pre_version} → #{upgrade_job_device.post_version}",
      result:      "success"
    )
  end

  def upgrade_logger
    Logger.new($stdout).tap { |l| l.progname = "Upgrade:#{device.hostname}" }
  end
end
