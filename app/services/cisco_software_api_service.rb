# app/services/cisco_software_api_service.rb
#
# Queries the Cisco Software / PSIRT API for Gold Star (Suggested) releases.
# Requires a Cisco API client ID & secret (free registration at apiconsole.cisco.com).
#
# Docs: https://developer.cisco.com/docs/support-apis/
#
require "faraday"
require "faraday/retry"
require "json"

class CiscoSoftwareApiService
  TOKEN_URL  = "https://cloudsso.cisco.com/as/token.oauth2".freeze
  BASE_URL   = "https://api.cisco.com/software/v4.0".freeze

  # Suggested/Gold release mnemonic used by Cisco API
  GOLD_MNEMONIC = "SUGGESTED".freeze

  attr_reader :errors

  def initialize
    @client_id     = ENV["CISCO_API_CLIENT_ID"]
    @client_secret = ENV["CISCO_API_CLIENT_SECRET"]
    @errors        = []
    @token_cache   = nil
    @token_expires = Time.current
  end

  def configured?
    @client_id.present? && @client_secret.present?
  end

  # Fetch suggested (gold) release for a given PID
  # pid: e.g. "C9300-24T", "ISR4451-X/K9"
  # Returns: { version:, image_name:, release_date:, raw: } or nil on failure
  def suggested_release_for_pid(pid)
    return nil unless configured?

    # Step 1: Get software types for the PID
    software_types = get_software_types(pid)
    return nil if software_types.blank?

    # Step 2: Find IOS-XE type ID
    iosxe_type = software_types.find { |t|
      t["softwareType"]&.match?(/IOS[\s-]*XE/i)
    }
    return nil unless iosxe_type

    type_id = iosxe_type["softwareTypeId"]

    # Step 3: Get suggested releases for this type
    releases = get_releases(pid, type_id)
    gold = releases&.find { |r| r["mnemonic"] == GOLD_MNEMONIC }
    return nil unless gold

    {
      version:      gold.dig("releaseFormat1"),
      mnemonic:     gold["mnemonic"],
      release_date: safe_parse_date(gold["releaseDate"]),
      image_name:   gold.dig("imageInfo", 0, "imageName"),
      image_md5:    gold.dig("imageInfo", 0, "md5Checksum"),
      image_sha512: gold.dig("imageInfo", 0, "sha512Checksum"),
      raw:          gold
    }
  rescue => e
    @errors << "API error for #{pid}: #{e.message}"
    Rails.logger.error("[CiscoSoftwareApiService] #{e.class}: #{e.message}")
    nil
  end

  # Sync all GoldImage records from Cisco API
  def sync_all_gold_images!
    results = { updated: [], failed: [], skipped: [] }

    GoldImage.all.each do |gi|
      pid = canonical_pid_for_platform(gi.platform)
      unless pid
        results[:skipped] << gi.platform
        next
      end

      data = suggested_release_for_pid(pid)
      unless data
        results[:failed] << gi.platform
        next
      end

      gi.update!(
        version:         data[:version],
        image_filename:  data[:image_name],
        image_md5:       data[:image_md5],
        image_sha512:    data[:image_sha512],
        release_date:    data[:release_date],
        source:          "cisco_api",
        last_updated_at: Time.current
      )
      results[:updated] << gi.platform
    end

    results
  end

  private

  def get_software_types(pid)
    response = conn.get("/software/v4.0/metadata/pidList/#{URI.encode_www_form_component(pid)}", {}, auth_headers)
    return nil unless response.success?
    JSON.parse(response.body).dig("productList", 0, "softwareType")
  end

  def get_releases(pid, type_id)
    response = conn.get(
      "/software/v4.0/metadata/mnemonics",
      { pid: pid, softwareTypeId: type_id, mnemonic: GOLD_MNEMONIC },
      auth_headers
    )
    return nil unless response.success?
    JSON.parse(response.body)["versions"]
  end

  def access_token
    return @token_cache if @token_cache && Time.current < @token_expires - 60

    response = Faraday.post(TOKEN_URL,
      { grant_type: "client_credentials", client_id: @client_id, client_secret: @client_secret },
      { "Content-Type" => "application/x-www-form-urlencoded" }
    )

    data           = JSON.parse(response.body)
    @token_cache   = data["access_token"]
    @token_expires = Time.current + data["expires_in"].to_i
    @token_cache
  end

  def auth_headers
    { "Authorization" => "Bearer #{access_token}" }
  end

  def conn
    @conn ||= Faraday.new(url: BASE_URL) do |f|
      f.request  :retry, max: 3, interval: 1, retry_statuses: [429, 503]
      f.response :raise_error
      f.adapter  Faraday.default_adapter
    end
  end

  # Map short platform name to a representative PID for API lookup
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

  def canonical_pid_for_platform(platform)
    normalized = platform.to_s.upcase.gsub(/[^A-Z0-9]/, "")
    PLATFORM_PID_MAP[normalized] ||
      PLATFORM_PID_MAP.find { |k, _| normalized.include?(k) }&.last
  end

  def safe_parse_date(str)
    Date.parse(str) rescue nil
  end
end
