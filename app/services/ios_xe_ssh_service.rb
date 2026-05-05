# app/services/ios_xe_ssh_service.rb
#
# Handles all SSH-based interactions with IOS-XE devices.
# Uses net-ssh and net-scp gems.
#
require "net/ssh"
require "net/scp"
require "timeout"

class IosXeSshService
  SSH_TIMEOUT     = 30   # seconds to establish connection
  CMD_TIMEOUT     = 60   # seconds to wait for command output
  UPGRADE_TIMEOUT = 3600 # 1 hour for file transfers / install operations

  # IOS-XE version patterns
  VERSION_PATTERNS = [
    /Cisco IOS XE Software, Version\s+([\d.()A-Za-z]+)/i,
    /Version\s+([\d.()A-Za-z]+),/i,
    /IOS-XE Software.*?Version\s+([\d.()A-Za-z]+)/i
  ].freeze

  # Platform/model patterns
  MODEL_PATTERNS = [
    /cisco\s+([\w-]+)\s+.*?processor/i,
    /Model\s+Number\s*:\s*([\w-]+)/i,
    /PID\s*:\s*([\w-]+)/i
  ].freeze

  attr_reader :device, :logger

  def initialize(device, logger: Rails.logger)
    @device = device
    @logger = logger
  end

  # ------------------------------------------------------------------
  # Public interface
  # ------------------------------------------------------------------

  # Connect and retrieve current IOS-XE version + platform details
  def poll_version
    result = { success: false }
    with_ssh do |ssh|
      output = run_command(ssh, "show version")
      result[:raw_output] = output
      result[:version]    = extract_version(output)
      result[:model]      = extract_model(output)
      result[:uptime]     = extract_uptime(output)
      result[:hostname]   = extract_hostname(output)
      result[:success]    = result[:version].present?
    end
    result
  rescue => e
    { success: false, error: e.message, error_class: e.class.name }
  end

  # Verify connectivity only
  def reachable?
    with_ssh { |ssh| run_command(ssh, "show clock") }
    true
  rescue
    false
  end

  # Transfer image file to device bootflash via SCP
  def transfer_image(local_path, remote_filename = nil)
    remote_filename ||= File.basename(local_path)
    remote_path = "bootflash:/#{remote_filename}"
    log "Transferring #{local_path} → #{remote_path}"

    Net::SCP.upload!(
      device.hostname,
      device.username,
      local_path,
      remote_path,
      ssh: ssh_options,
      verbose: false
    ) { |ch, name, sent, total|
      pct = total > 0 ? (sent.to_f / total * 100).round : 0
      log "  Transfer progress: #{pct}% (#{sent}/#{total} bytes)"
    }

    { success: true, remote_path: remote_path }
  rescue => e
    { success: false, error: e.message }
  end

  # Verify MD5 of transferred image on device
  def verify_image_md5(filename, expected_md5)
    result = {}
    with_ssh do |ssh|
      output = run_command(ssh, "verify /md5 bootflash:#{filename}", timeout: 120)
      if (match = output.match(/MD5\s+of\s+.+\s+=\s+([a-f0-9]{32})/i))
        result[:device_md5] = match[1]
        result[:match]      = result[:device_md5].casecmp(expected_md5).zero?
        result[:success]    = true
      else
        result[:success] = false
        result[:error]   = "Could not parse MD5 from output"
      end
    end
    result
  rescue => e
    { success: false, error: e.message }
  end

  # Run 'install add' to stage the image
  def install_add(filename)
    run_install_command(
      "install add file bootflash:#{filename} activate commit",
      success_pattern: /INSTALL-5-INSTALL_COMPLETED_SUCCESSFULLY/,
      timeout: UPGRADE_TIMEOUT
    )
  end

  # Run 'install activate' (when doing two-step upgrade)
  def install_activate(filename)
    run_install_command(
      "install activate file bootflash:#{filename}",
      success_pattern: /INSTALL-5-INSTALL_START_OVER_WITH_SMUPGRADE/,
      timeout: UPGRADE_TIMEOUT
    )
  end

  # One-shot install add/activate/commit (preferred for most IOS-XE 16.x+)
  def install_one_shot(filename)
    run_install_command(
      "install add file bootflash:#{filename} activate commit",
      success_pattern: /INSTALL-5-INSTALL_COMPLETED_SUCCESSFULLY/,
      timeout: UPGRADE_TIMEOUT
    )
  end

  # Reload device
  def reload!(save_config: true)
    with_ssh do |ssh|
      run_command(ssh, "write memory") if save_config
      # Send reload — device won't respond after this
      begin
        ssh.open_channel do |ch|
          ch.exec("reload\n") do |_, success|
            ch.send_data("\n") # confirm prompt
          end
        end
        ssh.loop(5)
      rescue
        # Expected — connection drops on reload
      end
    end
    { success: true }
  rescue => e
    # Connection close on reload is normal
    e.message.include?("closed") ? { success: true } : { success: false, error: e.message }
  end

  # Wait for device to come back after reload (poll until reachable)
  def wait_for_reload(timeout: 900, interval: 30)
    deadline = Time.current + timeout
    log "Waiting for device to reload (max #{timeout}s)..."
    sleep interval # Initial wait — device takes time to go down

    until Time.current > deadline
      if reachable?
        log "Device is back online"
        return { success: true }
      end
      log "  Still waiting... (#{(deadline - Time.current).to_i}s remaining)"
      sleep interval
    end
    { success: false, error: "Device did not come back within #{timeout}s" }
  end

  # Run arbitrary show command
  def run_show(command)
    result = {}
    with_ssh do |ssh|
      result[:output]  = run_command(ssh, command)
      result[:success] = true
    end
    result
  rescue => e
    { success: false, error: e.message }
  end

  # Get full install summary
  def show_install_summary
    run_show("show install summary")
  end

  # List bootflash contents
  def show_bootflash
    run_show("dir bootflash:")
  end

  # Delete old image from bootflash
  def delete_image(filename)
    with_ssh do |ssh|
      run_command(ssh, "delete /force bootflash:#{filename}", timeout: 60)
    end
    { success: true }
  rescue => e
    { success: false, error: e.message }
  end

  # ------------------------------------------------------------------
  # Private helpers
  # ------------------------------------------------------------------
  private

  def with_ssh(&block)
    Timeout.timeout(SSH_TIMEOUT + CMD_TIMEOUT) do
      Net::SSH.start(
        device.hostname,
        device.username,
        ssh_options
      ) do |ssh|
        block.call(ssh)
      end
    end
  end

  def ssh_options
    opts = {
      port:            device.port || 22,
      non_interactive: true,
      timeout:         SSH_TIMEOUT,
      keepalive:       true,
      keepalive_interval: 60
    }

    if device.auth_method == "key" && device.ssh_key_path.present?
      opts[:keys]                  = [device.ssh_key_path]
      opts[:auth_methods]          = ["publickey"]
    else
      opts[:password]              = device.password
      opts[:auth_methods]          = ["password", "keyboard-interactive"]
    end

    # Disable strict host key checking for lab — tune for production
    opts[:verify_host_key]         = :never

    opts
  end

  # Run a single command and collect output via PTY
  def run_command(ssh, command, timeout: CMD_TIMEOUT)
    output = ""
    channel = ssh.open_channel do |ch|
      ch.request_pty do |_, success|
        raise "PTY request failed" unless success
      end
      ch.exec(command) do |_, success|
        raise "Exec failed for: #{command}" unless success

        ch.on_data         { |_, data| output += data }
        ch.on_extended_data { |_, _, data| output += data }
        ch.on_close        { }
      end
    end

    channel.wait
    # Strip terminal escape sequences and IOS-XE pagination artifacts
    clean_output(output)
  end

  def run_install_command(command, success_pattern:, timeout: UPGRADE_TIMEOUT)
    output = ""
    with_ssh do |ssh|
      channel = ssh.open_channel do |ch|
        ch.request_pty
        ch.exec(command) do |_, _|
          ch.on_data do |_, data|
            output += data
            log data.strip unless data.strip.empty?
          end
          ch.on_extended_data { |_, _, data| output += data }
        end
      end
      Timeout.timeout(timeout) { channel.wait }
    end

    success = output.match?(success_pattern)
    { success: success, output: clean_output(output) }
  rescue Timeout::Error
    { success: false, error: "Install command timed out after #{timeout}s", output: output }
  rescue => e
    { success: false, error: e.message, output: output }
  end

  def clean_output(raw)
    raw
      .gsub(/\e\[[0-9;]*[a-zA-Z]/, "")  # ANSI escape codes
      .gsub(/\r/, "")
      .gsub(/--More--.*?\r/m, "")        # IOS-XE pagination
      .strip
  end

  def extract_version(output)
    VERSION_PATTERNS.each do |pattern|
      match = output.match(pattern)
      return match[1].strip if match
    end
    nil
  end

  def extract_model(output)
    MODEL_PATTERNS.each do |pattern|
      match = output.match(pattern)
      return match[1].strip.upcase if match
    end
    nil
  end

  def extract_uptime(output)
    match = output.match(/uptime is (.+)/i)
    match ? match[1].strip : nil
  end

  def extract_hostname(output)
    match = output.match(/^(\S+)\s+uptime is/i)
    match ? match[1] : nil
  end

  def log(msg)
    logger.info("[IosXeSshService][#{device.hostname}] #{msg}")
  end
end
