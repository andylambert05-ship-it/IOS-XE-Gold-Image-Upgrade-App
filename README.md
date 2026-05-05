# IOS-XE Manager — Setup & Deployment Guide

## Overview

A Ruby on Rails 7.1 application for managing Cisco IOS-XE device inventory,
tracking version compliance against Cisco Gold Star recommendations,
and orchestrating bulk software upgrades via SSH/SCP.

---

## Architecture

```
┌─────────────────────────────────────────────────┐
│                  Rails App                      │
│                                                 │
│  Controllers ──► Views (Tailwind + Alpine.js)  │
│       │                                         │
│  Services ──────────────────────────────────    │
│  ├── IosXeSshService    (net-ssh / net-scp)     │
│  ├── CiscoSoftwareApiService  (Faraday)         │
│  └── UpgradeOrchestratorService                 │
│       │                                         │
│  Background Jobs (Sidekiq + Redis)              │
│  ├── DevicePollJob                              │
│  ├── PollAllDevicesJob                          │
│  ├── DeviceUpgradeJob                           │
│  └── SyncGoldImagesJob                         │
│                                                 │
│  Database: SQLite (dev) / PostgreSQL (prod)     │
└─────────────────────────────────────────────────┘
         │ SSH/SCP
         ▼
   IOS-XE Devices
   (Routers, Switches, WLCs)
```

---

## Prerequisites

- Ruby 3.2.x
- Redis (for Sidekiq background jobs)
- SSH access to IOS-XE devices from the Rails server
- IOS-XE image .bin files accessible on the Rails server filesystem
- (Optional) Cisco API credentials for Gold Star auto-sync

---

## Installation

### 1. Clone and Install

```bash
git clone <your-repo-url> iosxe_manager
cd iosxe_manager

bundle install
```

### 2. Database Setup

```bash
rails db:create
rails db:migrate
rails db:seed          # Seeds gold image defaults
```

### 3. Environment Variables

Create `.env` or set environment variables:

```bash
# REQUIRED in production — 32-byte random string for credential encryption
ENCRYPTION_KEY="$(openssl rand -hex 16)"

# REQUIRED for background jobs
REDIS_URL="redis://localhost:6379/0"

# OPTIONAL — Cisco Software API (auto-sync Gold Star versions)
# Register free at https://apiconsole.cisco.com
CISCO_API_CLIENT_ID="your_client_id"
CISCO_API_CLIENT_SECRET="your_client_secret"

# OPTIONAL — Production database
DATABASE_URL="postgresql://user:pass@localhost/iosxe_manager_production"

# Rails
RAILS_ENV="production"
SECRET_KEY_BASE="$(rails secret)"
```

### 4. Start Services

```bash
# Development (3 terminals):
redis-server                          # Terminal 1
bundle exec sidekiq -q default -q polling -q upgrades   # Terminal 2
rails server                          # Terminal 3

# Or with Foreman:
# Create Procfile:
echo "web: rails server
worker: bundle exec sidekiq -q default -q polling -q upgrades" > Procfile
foreman start
```

### 5. Seed Gold Images

Navigate to **Gold Images** and click **Seed Defaults**, or run:

```bash
rails runner "GoldImage.seed_builtins!"
```

---

## Usage Guide

### Adding Devices

1. Go to **Devices → Add Device**
2. Enter hostname/IP, platform (e.g., C9300), credentials
3. Click **Poll** to immediately retrieve the current IOS-XE version

### CSV Import

Import devices in bulk via **Devices → Import CSV**.

Expected CSV format:
```csv
name,hostname,platform,device_type,username,password,site,port
CORE-SW-01,10.10.1.1,C9300,switch,admin,Cisco123!,Station-1,22
CORE-SW-02,10.10.1.2,C9300,switch,admin,Cisco123!,Station-1,22
EDGE-RTR-01,10.10.1.254,ISR4451,router,admin,Cisco123!,Station-1,22
```

### Polling Devices

- **Individual poll**: Device → Poll Now
- **Bulk poll**: Devices list → Poll All Devices button
- **Scheduled**: Set up a cron job calling `PollAllDevicesJob.perform_later`

Cron example (polls every 4 hours):
```
0 */4 * * * cd /app && bundle exec rails runner "PollAllDevicesJob.perform_later"
```

### Creating an Upgrade Job

1. Download IOS-XE image from software.cisco.com onto the Rails server
2. Go to **Upgrade Jobs → Create Upgrade Job**
3. Set target version, image path, select devices
4. Click **Save & Start Now** or save and start later

### Upgrade Workflow

For each device, the orchestrator runs these stages automatically:

```
preflight → transfer → verify_transfer → install → reload → wait_online → verify_version → cleanup
```

- **preflight**: SSH in, check current version, verify disk space
- **transfer**: SCP image to bootflash:
- **verify_transfer**: MD5 hash verification on device
- **install**: `install add file bootflash:<image> activate commit`
- **reload**: Send reload command
- **wait_online**: Poll SSH until device responds (up to 15 min)
- **verify_version**: Confirm new version matches target
- **cleanup**: `install remove inactive`

### Gold Star Sync

Via Cisco API (recommended):
1. Register at https://apiconsole.cisco.com (free)
2. Create an app and get Client ID/Secret
3. Set `CISCO_API_CLIENT_ID` and `CISCO_API_CLIENT_SECRET`
4. Click **Gold Images → Sync from Cisco API**

Manual override: Edit any gold image record directly.

---

## IOS-XE Device Requirements

Ensure devices have:
- SSH enabled: `ip ssh version 2`
- SCP server enabled: `ip scp server enable`
- Sufficient bootflash space (typically 2+ GB free)
- Your Rails server IP in ACLs / VTY access lists

Recommended device config:
```
aaa authentication login default local
aaa authorization exec default local
username admin privilege 15 secret <password>
ip ssh version 2
ip scp server enable
line vty 0 15
 login local
 transport input ssh
```

---

## Production Deployment

### Docker

```dockerfile
FROM ruby:3.2-slim
RUN apt-get update && apt-get install -y nodejs redis-server libpq-dev openssh-client
WORKDIR /app
COPY Gemfile* ./
RUN bundle install --without development test
COPY . .
RUN RAILS_ENV=production bundle exec rails assets:precompile
CMD ["bundle", "exec", "rails", "server", "-e", "production"]
```

### Security Recommendations

1. **Rotate ENCRYPTION_KEY** if compromised — all stored credentials will need re-entry
2. **Protect Sidekiq UI**: Add authentication to `/sidekiq` route in production
3. **HTTPS only**: Deploy behind nginx/Caddy with TLS
4. **Limit SSH source IP**: Configure VTY ACLs on devices to only allow the Rails server IP
5. **Use SSH keys**: Prefer key-based auth over passwords where possible

---

## File Structure

```
iosxe_manager/
├── app/
│   ├── controllers/
│   │   ├── application_controller.rb
│   │   ├── dashboard_controller.rb
│   │   ├── devices_controller.rb
│   │   ├── upgrade_jobs_controller.rb
│   │   └── gold_images_controller.rb
│   ├── models/
│   │   ├── device.rb
│   │   ├── upgrade_job.rb          (also contains UpgradeJobDevice, GoldImage, AuditLog)
│   ├── services/
│   │   ├── ios_xe_ssh_service.rb
│   │   ├── cisco_software_api_service.rb
│   │   └── upgrade_orchestrator_service.rb
│   ├── jobs/
│   │   └── device_poll_job.rb      (also contains PollAll, DeviceUpgrade, SyncGoldImages)
│   └── views/
│       ├── layouts/application.html.erb
│       ├── dashboard/index.html.erb
│       ├── devices/{index,show,_form,_device_row}.html.erb
│       ├── upgrade_jobs/{new,show,index}.html.erb
│       └── gold_images/index.html.erb
├── config/routes.rb
├── db/schema_reference.rb         ← run migrations from here
└── README.md
```

---

## Extending the App

### Add Scheduled Polling

In `config/initializers/sidekiq.rb`:
```ruby
Sidekiq::Cron::Job.create(
  name: "Poll all devices - every 4 hours",
  cron: "0 */4 * * *",
  class: "PollAllDevicesJob"
)
```
(Requires `sidekiq-cron` gem)

### Add PSIRT / CVE Integration

Cisco's PSIRT API can be added to `CiscoSoftwareApiService` to flag devices running vulnerable versions — excellent for your fire rescue use case where uptime and security both matter.

### Add Email/Slack Alerts

Hook into `AuditLog.record` calls to fire notifications when:
- Devices become unreachable
- Upgrade jobs fail
- Devices fall out of compliance

### Multi-user / Auth

Add Devise gem for authentication. Scope audit logs by `current_user`.
