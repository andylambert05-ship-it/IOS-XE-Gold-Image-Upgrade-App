# app/services/cisco_cco_download_service.rb
#
# Integrates with Cisco's Software Download API (OAuth2 + Support APIs)
# to search, browse, and download IOS-XE images directly from CCO.
#
# API Docs:
#   https://developer.cisco.com/docs/support-apis/
#   https://developer.cisco.com/docs/software-download/
#
# Flow:
#   1. OAuth2 client_credentials token from cloudsso.cisco.com
#   2. /software/v4.0/metadata/pidList/<PID>   → software types
#   3. /software/v4.0/metadata/mnemonics        → release list
#   4. /software/v4.0/metadata/fileInfo         → image files for a release
#   5. /software/v4.0/downloads/download/<fileId> → actual binary download
#
require "faraday"
require "faraday/retry"
require "json"
require "net/http"
require "uri"

class CiscoCcoDownloadService
  TOKEN_URL    = "https://cloudsso.cisco.com/as/token.oauth2".freeze
  API_BASE     = "https://api.cisco.com".freeze
  DOWNLOAD_BASE = "https://software.cisco.com".freeze

  # Download images into this directory on the server
  DEFAULT_IMAGE_DIR = Rails.root.join("storage", "iosxe_images").freeze

  attr_reader :errors, :client_id, :client_secret

  def initialize(client_id: nil, client_secret: nil)
    @client_id     = client_id     || ENV["CISCO_API_CLIENT_ID"]
    @client_secret = client_secret || ENV["CISCO_API_CLIENT_SECRET"]
    @errors        = []
    @token_cache   = nil
    @token_expires = Time.current
    FileUtils.mkdir_p(DEFAULT_IMAGE_DIR)
  end

  def configured?
    @client_id.present? && @client_secret.present?
  end

  # ------------------------------------------------------------------
  # Step 1: Get available software types for a platform PID
  # Returns array of { id:, name: }
  # ------------------------------------------------------------------
  def software_types_for_pid(pid)
    return [] unless configured?
    response = api_get("/software/v4.0/metadata/pidList/#{URI.encode_www_form_component(pid)}")
    return [] unless response[:success]

    types = response[:data].dig("productList", 0, "softwareType") || []
    types.map { |t| { id: t["softwareTypeId"], name: t["softwareType"] } }
         .select { |t| t[:name]&.match?(/IOS[\s-]?XE/i) }
  rescue => e
    @errors << e.message
    []
  end

  # ------------------------------------------------------------------
  # Step 2: Get all releases for a PID + software type
  # mnemonic filter: "SUGGESTED" (gold), "DEFERRED", nil (all)
  # Returns array of release hashes
  # ------------------------------------------------------------------
  def releases_for_pid(pid, software_type_id, mnemonic: nil)
    return [] unless configured?
    params = { pid: pid, softwareTypeId: software_type_id }
    params[:mnemonic] = mnemonic if mnemonic.present?

    response = api_get("/software/v4.0/metadata/mnemonics", params)
    return [] unless response[:success]

    releases = response[:data]["versions"] || []
    releases.map do |r|
      {
        version:      r["releaseFormat1"],
        mnemonic:     r["mnemonic"],
        release_date: r["releaseDate"],
        train:        r["releaseFormat2"],
        software_type_id: software_type_id,
        pid:          pid
      }
    end
  rescue => e
    @errors << e.message
    []
  end

  # ------------------------------------------------------------------
  # Step 3: Get downloadable image files for a specific release
  # Returns array of file info hashes
  # ------------------------------------------------------------------
  def image_files_for_release(pid, software_type_id, version)
    return [] unless configured?
    params = { pid: pid, softwareTypeId: software_type_id, release: version }

    response = api_get("/software/v4.0/metadata/fileInfo", params)
    return [] unless response[:success]

    files = response[:data]["fileInfoList"] || []
    files
      .select { |f| f["fileName"]&.match?(/\.bin$/i) }  # Only .bin images
      .map do |f|
        {
          file_id:       f["fileId"],
          file_name:     f["fileName"],
          file_size:     f["fileSize"].to_i,
          file_size_mb:  (f["fileSize"].to_i / 1024.0 / 1024).round(1),
          md5_checksum:  f["md5Checksum"],
          sha512:        f["sha512Checksum"],
          description:   f["fileDescription"],
          encrypted:     f["encrypted"] == "Y",
          download_url:  f["downloadURL"]
        }
      end
  rescue => e
    @errors << e.message
    []
  end

  # ------------------------------------------------------------------
  # Step 4: Download an image file by fileId
  # Streams the download and saves to DEFAULT_IMAGE_DIR
  # Yields progress: { downloaded_bytes:, total_bytes:, pct: }
  # ------------------------------------------------------------------
  def download_image(file_id:, file_name:, expected_md5: nil, &progress_block)
    return { success: false, error: "API not configured" } unless configured?

    dest_path = DEFAULT_IMAGE_DIR.join(file_name).to_s

    # Don't re-download if already present and MD5 matches
    if File.exist?(dest_path) && expected_md5.present?
      local_md5 = Digest::MD5.file(dest_path).hexdigest
      if local_md5.casecmp(expected_md5).zero?
        return { success: true, path: dest_path, cached: true }
      end
    end

    # Get the download URL (may redirect)
    download_url = resolve_download_url(file_id)
    return { success: false, error: "Could not resolve download URL for file #{file_id}" } unless download_url

    Rails.logger.info("[CiscoCcoDownload] Downloading #{file_name} from #{download_url}")

    # Stream download with progress
    total_bytes      = 0
    downloaded_bytes = 0

    File.open(dest_path, "wb") do |file|
      uri = URI.parse(download_url)
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                      read_timeout: 3600, open_timeout: 30) do |http|
        request = Net::HTTP::Get.new(uri)
        request["Authorization"] = "Bearer #{access_token}"
        request["User-Agent"]    = "IOS-XE-Manager/1.0"

        http.request(request) do |response|
          unless response.is_a?(Net::HTTPSuccess) || response.is_a?(Net::HTTPRedirection)
            raise "Download failed: HTTP #{response.code} #{response.message}"
          end

          # Follow redirect if needed
          if response.is_a?(Net::HTTPRedirection)
            return download_via_redirect(response["Location"], dest_path, &progress_block)
          end

          total_bytes = response["Content-Length"].to_i
          response.read_body do |chunk|
            file.write(chunk)
            downloaded_bytes += chunk.size
            if progress_block && total_bytes > 0
              progress_block.call(
                downloaded_bytes: downloaded_bytes,
                total_bytes:      total_bytes,
                pct:              (downloaded_bytes.to_f / total_bytes * 100).round(1)
              )
            end
          end
        end
      end
    end

    # Verify MD5 after download
    if expected_md5.present?
      actual_md5 = Digest::MD5.file(dest_path).hexdigest
      unless actual_md5.casecmp(expected_md5).zero?
        File.delete(dest_path)
        return { success: false, error: "MD5 mismatch after download. File may be corrupt." }
      end
    end

    Rails.logger.info("[CiscoCcoDownload] ✓ Download complete: #{dest_path}")
    { success: true, path: dest_path, file_name: file_name, size_bytes: downloaded_bytes }

  rescue => e
    File.delete(dest_path) if File.exist?(dest_path)
    Rails.logger.error("[CiscoCcoDownload] Download failed: #{e.class}: #{e.message}")
    { success: false, error: e.message }
  end

  # ------------------------------------------------------------------
  # High-level: Find and return the Gold Star image for a platform
  # Combines steps 1-3 into a single call
  # ------------------------------------------------------------------
  def gold_star_image_for_pid(pid)
    return nil unless configured?

    types = software_types_for_pid(pid)
    return nil if types.empty?

    type_id  = types.first[:id]
    releases = releases_for_pid(pid, type_id, mnemonic: "SUGGESTED")
    return nil if releases.empty?

    gold_release = releases.first
    files        = image_files_for_release(pid, type_id, gold_release[:version])
    return nil if files.empty?

    # Prefer the standard .bin (not universal, not sub-package)
    image = files.find { |f| f[:file_name] !~ /universal|subpkg/i } || files.first

    {
      version:      gold_release[:version],
      mnemonic:     gold_release[:mnemonic],
      release_date: gold_release[:release_date],
      file_id:      image[:file_id],
      file_name:    image[:file_name],
      file_size_mb: image[:file_size_mb],
      md5_checksum: image[:md5_checksum],
      sha512:       image[:sha512]
    }
  rescue => e
    @errors << e.message
    nil
  end

  # ------------------------------------------------------------------
  # List already-downloaded images on the server
  # ------------------------------------------------------------------
  def local_images
    Dir.glob(DEFAULT_IMAGE_DIR.join("*.bin").to_s).map do |path|
      {
        path:        path,
        file_name:   File.basename(path),
        size_mb:     (File.size(path) / 1024.0 / 1024).round(1),
        modified_at: File.mtime(path)
      }
    end.sort_by { |f| -f[:modified_at].to_i }
  end

  # ------------------------------------------------------------------
  # Delete a local image
  # ------------------------------------------------------------------
  def delete_local_image(file_name)
    path = DEFAULT_IMAGE_DIR.join(File.basename(file_name)).to_s
    return { success: false, error: "File not found" } unless File.exist?(path)
    File.delete(path)
    { success: true }
  end

  # Map short platform name → representative PID for API queries
  PLATFORM_PID_MAP = {
    "C9200"   => "C9200-24T",
    "C9200L"  => "C9200L-24T-4G",
    "C9300"   => "C9300-24T",
    "C9300L"  => "C9300L-24T-4G",
    "C9300X"  => "C9300X-24Y",
    "C9400"   => "C9404R",
    "C9500"   => "C9500-24Y4C",
    "C9500H"  => "C9500H-32QC",
    "C9600"   => "C9606R",
    "C9800"   => "C9800-40-K9",
    "ISR4321" => "ISR4321/K9",
    "ISR4331" => "ISR4331/K9",
    "ISR4351" => "ISR4351/K9",
    "ISR4431" => "ISR4431/K9",
    "ISR4451" => "ISR4451-X/K9",
    "ASR1001X" => "ASR1001-X",
    "ASR1002X" => "ASR1002-X",
    "ASR1006X" => "ASR1006-X",
    "CSR1000V" => "CSR1000V",
    "C8000V"   => "C8000V",
    "C8200"    => "C8200-1N-4T",
    "C8300"    => "C8300-1N1S-4T2X",
    "C8500"    => "C8500-12X4QC",
  }.freeze

  def pid_for_platform(platform)
    normalized = platform.to_s.upcase.gsub(/[^A-Z0-9]/, "")
    PLATFORM_PID_MAP[normalized] ||
      PLATFORM_PID_MAP.find { |k, _| normalized.start_with?(k) }&.last
  end

  private

  def access_token
    return @token_cache if @token_cache && Time.current < @token_expires - 60

    response = Faraday.post(TOKEN_URL,
      { grant_type: "client_credentials",
        client_id:     @client_id,
        client_secret: @client_secret },
      { "Content-Type" => "application/x-www-form-urlencoded" }
    )

    raise "Token request failed: #{response.status}" unless response.success?

    data           = JSON.parse(response.body)
    @token_cache   = data["access_token"]
    @token_expires = Time.current + data["expires_in"].to_i
    @token_cache
  rescue => e
    raise "CCO OAuth failed: #{e.message}"
  end

  def api_get(path, params = {})
    response = api_conn.get(path, params, { "Authorization" => "Bearer #{access_token}" })
    { success: response.success?, data: JSON.parse(response.body), status: response.status }
  rescue => e
    { success: false, error: e.message, data: {} }
  end

  def api_conn
    @api_conn ||= Faraday.new(url: API_BASE) do |f|
      f.request  :retry, max: 3, interval: 2, retry_statuses: [429, 503]
      f.response :raise_error
      f.adapter  Faraday.default_adapter
    end
  end

  def resolve_download_url(file_id)
    response = api_get("/software/v4.0/downloads/download/#{file_id}")
    response.dig(:data, "downloadURL") || response.dig(:data, "url")
  end

  def download_via_redirect(url, dest_path, &progress_block)
    # Follow CCO redirects (typically to akamai CDN)
    total_bytes = downloaded_bytes = 0
    uri = URI.parse(url)

    File.open(dest_path, "wb") do |file|
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                      read_timeout: 3600) do |http|
        http.get(uri.request_uri) do |response|
          total_bytes = response["Content-Length"].to_i
          response.read_body do |chunk|
            file.write(chunk)
            downloaded_bytes += chunk.size
            progress_block&.call(
              downloaded_bytes: downloaded_bytes,
              total_bytes:      total_bytes,
              pct:              total_bytes > 0 ? (downloaded_bytes.to_f / total_bytes * 100).round(1) : 0
            )
          end
        end
      end
    end

    { success: true, path: dest_path, size_bytes: downloaded_bytes }
  end
end
