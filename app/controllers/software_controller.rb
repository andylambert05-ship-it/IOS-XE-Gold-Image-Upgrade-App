# app/controllers/software_controller.rb
#
# Handles the Cisco CCO software download UI:
#   - Browse/search available IOS-XE releases
#   - Show image files for a release
#   - Initiate and track downloads
#   - Manage locally downloaded images
#
class SoftwareController < ApplicationController
  before_action :require_cco_configured!

  # GET /software — main hub: local images + download history
  def index
    @svc             = CiscoCcoDownloadService.new
    @local_images    = @svc.local_images
    @download_history = CcoDownloadRequest.recent.limit(20)
    @platforms       = GoldImage.sorted.pluck(:platform)
  end

  # GET /software/browse?platform=C9300
  # Fetches all available IOS-XE releases for a platform from CCO
  def browse
    @platform = params[:platform]
    unless @platform.present?
      return redirect_to software_index_path, alert: "Select a platform first."
    end

    @svc = CiscoCcoDownloadService.new
    @pid = @svc.pid_for_platform(@platform)

    unless @pid
      return redirect_to software_index_path,
             alert: "No Cisco PID mapping found for platform '#{@platform}'."
    end

    # Get software types first
    @software_types = @svc.software_types_for_pid(@pid)
    if @software_types.empty?
      respond_to do |format|
        format.html { redirect_to software_index_path, alert: "No IOS-XE software types found for #{@pid}." }
        format.json { render json: { gold_releases: [], all_releases: [], error: "No software types found" } }
      end
      return
    end

    type_id = params[:software_type_id] || @software_types.first[:id]

    # Get releases
    @gold_releases = @svc.releases_for_pid(@pid, type_id, mnemonic: "SUGGESTED")
    @all_releases  = @svc.releases_for_pid(@pid, type_id)

    @selected_type_id = type_id
    @platforms = GoldImage.sorted.pluck(:platform)

    respond_to do |format|
      format.html
      format.json {
        render json: {
          gold_releases: @gold_releases,
          all_releases:  @all_releases,
          software_types: @software_types,
          pid: @pid
        }
      }
    end
  end

  # GET /software/images?platform=C9300&software_type_id=xxx&version=17.09.05
  # Lists downloadable image files for a specific release
  def images
    @platform        = params[:platform]
    @version         = params[:version]
    @software_type_id = params[:software_type_id]

    svc  = CiscoCcoDownloadService.new
    @pid = svc.pid_for_platform(@platform)

    @images = svc.image_files_for_release(@pid, @software_type_id, @version)

    # Mark which images are already downloaded locally
    local_names = svc.local_images.map { |i| i[:file_name] }
    @images.each { |img| img[:downloaded] = local_names.include?(img[:file_name]) }

    respond_to do |format|
      format.html { render partial: "software/image_list", locals: { images: @images, platform: @platform, version: @version } }
      format.json { render json: @images }
    end
  end

  # POST /software/download
  # Initiates a background CCO download
  def download
    svc = CiscoCcoDownloadService.new

    req = CcoDownloadRequest.create!(
      file_id:         params[:file_id],
      file_name:       params[:file_name],
      file_size_bytes: params[:file_size_bytes].to_i,
      expected_md5:    params[:md5_checksum],
      expected_sha512: params[:sha512],
      platform:        params[:platform],
      version:         params[:version],
      status:          "queued"
    )

    job = CcoImageDownloadJob.perform_later(req.id)
    req.update!(sidekiq_job_id: job.provider_job_id)

    AuditLog.record(
      action: "image_download_queued",
      detail: "#{params[:file_name]} for #{params[:platform]} #{params[:version]}"
    )

    respond_to do |format|
      format.html { redirect_to software_index_path, notice: "Download queued: #{params[:file_name]}" }
      format.json { render json: { download_request_id: req.id, status: "queued" } }
    end
  end

  # DELETE /software/local_image
  # Removes a downloaded image file from the server
  def delete_local
    svc    = CiscoCcoDownloadService.new
    result = svc.delete_local_image(params[:file_name])

    if result[:success]
      # Mark any download requests for this file as deleted
      CcoDownloadRequest.where(file_name: params[:file_name])
                        .update_all(status: "deleted", local_path: nil)
      redirect_to software_index_path, notice: "Deleted #{params[:file_name]}"
    else
      redirect_to software_index_path, alert: result[:error]
    end
  end

  # GET /software/download_status/:id — JSON status for polling
  def download_status
    req = CcoDownloadRequest.find(params[:id])
    render json: {
      id:               req.id,
      status:           req.status,
      status_label:     req.status_label,
      progress_pct:     req.progress_pct,
      downloaded_mb:    req.downloaded_mb,
      file_size_mb:     req.file_size_mb,
      error_message:    req.error_message,
      local_path:       req.local_path,
      complete:         req.complete?
    }
  end

  private

  def require_cco_configured!
    svc = CiscoCcoDownloadService.new
    unless svc.configured?
      redirect_to software_setup_path,
        alert: "Cisco CCO API credentials are not configured. Set CISCO_API_CLIENT_ID and CISCO_API_CLIENT_SECRET."
    end
  end
end

# app/controllers/software_setup_controller.rb
# Setup page shown when CCO credentials aren't configured
class SoftwareSetupController < ApplicationController
  skip_before_action :require_cco_configured! rescue nil

  def show
    @configured = CiscoCcoDownloadService.new.configured?
    @local_images = CiscoCcoDownloadService.new.local_images rescue []
  end
end
