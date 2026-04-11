# QuickDrop iOS

Automatic photo and video sync client for [QuickDrop](https://github.com/gzussa/QuickDrop).

## Requirements

- iOS 17.0+
- Xcode 16.0+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (for project generation)

## Setup

1. **Install XcodeGen** (if not already installed):
   ```bash
   brew install xcodegen
   ```

2. **Generate the Xcode project**:
   ```bash
   cd quickdrop-ios
   xcodegen generate
   ```

3. **Open in Xcode**:
   ```bash
   open QuickDrop.xcodeproj
   ```

4. **Configure signing**: In Xcode, select the QuickDrop target → Signing & Capabilities → set your development team.

5. **Build and run** on a simulator or device.

## Architecture

```
QuickDrop/
├── App/              # @main entry point, AppState
├── API/              # URLSession HTTP client, request/response models
├── Auth/             # Keychain storage, AuthManager (login/logout)
├── Sync/             # SyncEngine, PhotoKit integration, BackgroundTasks
├── Views/            # SwiftUI screens (Login, Sync, Cleanup, Settings)
├── Utilities/        # Logging, NetworkMonitor, NotificationManager
└── Resources/        # Info.plist, Assets.xcassets
```

### Key flows

- **Login**: Calls `POST /api/mobile/register-device` → stores bearer token in iOS Keychain
- **Sync**: Enumerates PhotoKit assets → diffs against server (`GET /api/mobile/synced`) → reconciles already-uploaded files → uploads new files in parallel via signed URL or multipart proxy → verifies each upload (`GET /api/mobile/verify`) → records in local SwiftData database
- **Cleanup**: Lists verified sync records → user selects items → requests PhotoKit deletion (moves to Recently Deleted)
- **Background sync**: Registered via `BGTaskScheduler` for periodic processing when the app is backgrounded; sends local notifications on completion or error
- **Pause / Cancel**: Sync can be paused mid-upload and resumed later, or cancelled entirely

### API Endpoints Used

| Endpoint | Method | Purpose |
|---|---|---|
| `/api/mobile/register-device` | POST | Login (exchange credentials for bearer token) |
| `/api/mobile/device` | DELETE | Logout (revoke token) |
| `/api/mobile/me` | GET | Account info and stats |
| `/api/mobile/signed-url` | POST | Get signed upload URL |
| `/api/mobile/upload` | POST | Multipart proxy upload (small files) |
| `/api/mobile/verify` | GET | Confirm upload exists on server |
| `/api/mobile/synced` | GET | List already-synced objects (pagination) |

### Upload strategy

- **Small files (≤ 10 MB)**: Uploaded in-memory via multipart proxy (`POST /api/mobile/upload`)
- **Large files (> 10 MB)**: Exported to a temp file on disk, then streamed via signed PUT URL to avoid memory pressure. SHA-256 is computed in 1 MB chunks.

### Retry & resilience

All uploads use exponential backoff retry (up to 3 attempts) for transient failures:
- Network timeouts and connectivity issues
- Server errors (HTTP 5xx)
- Rate limiting (HTTP 429)

Non-retryable errors (auth failures, 4xx) fail immediately.

### Server reconciliation

On each sync, the engine fetches the full list of server objects and cross-references them with local assets by filename + date path. Assets already on the server (e.g. after a reinstall or new device) are marked as synced without re-uploading.

### Notifications

The app sends local notifications only in meaningful situations:
- **Background sync complete** with uploads or failures
- **Sync blocked** (auth expired, no network, photo access denied)

Notifications are never sent for zero-work syncs or foreground operations.

### Network awareness

- **Wi-Fi Only mode**: When enabled in Settings, sync only runs on Wi-Fi connections. The Sync tab shows a warning when waiting for Wi-Fi.
- **Network monitoring**: Uses `NWPathMonitor` to track connectivity in real time.
- The "Sync Now" button is disabled when sync isn't allowed under current conditions.

## Testing on a Real Device

PhotoKit and background sync only work on a physical iPhone — the simulator has a limited photo library and does not support `BGTaskScheduler`. Follow these steps to deploy and test on your device.

### Prerequisites

- An **Apple Developer account** (free or paid). A free account works for on-device testing but limits you to 3 app IDs and 7-day provisioning profiles.
- Your iPhone running **iOS 17.0 or later**, connected via USB or on the same Wi-Fi network.
- Your QuickDrop server reachable from the phone (LAN IP or public URL).

### 1. Configure signing

1. Open `QuickDrop.xcodeproj` in Xcode.
2. Select the **QuickDrop** target in the project navigator.
3. Go to **Signing & Capabilities**.
4. Check **Automatically manage signing**.
5. Select your **Team** (your Apple ID or organization).
6. If the bundle identifier `com.quickdrop.ios` conflicts, Xcode will prompt you to change it — pick something unique like `com.yourname.quickdrop`.

### 2. Trust your developer certificate on the iPhone

The first time you deploy from a free account:

1. On the iPhone, go to **Settings → General → VPN & Device Management**.
2. Tap your developer certificate under **Developer App**.
3. Tap **Trust**.

### 3. Select your device and build

1. Connect your iPhone via USB (or enable **Wi-Fi debugging**: Window → Devices and Simulators → check "Connect via network").
2. In the Xcode toolbar, select your iPhone from the device dropdown (instead of a simulator).
3. Press **Cmd+R** to build and run.
4. On first launch, the app will request **Photo Library** access — grant **Full Access** for a complete sync.
5. The app will also request **Notification** permission — allow it to receive background sync status updates.

### 4. Point at your dev server

The app needs to reach your QuickDrop server from the phone:

- **Same LAN**: Find your Mac's IP (`ifconfig en0 | grep inet`), then enter `http://192.168.x.x:8080` in the app's Server field. The `Info.plist` has `NSAllowsLocalNetworking` enabled so plain HTTP works on local networks.
- **Public/tunneled**: If your server is publicly accessible (or behind something like ngrok/Cloudflare Tunnel), use the HTTPS URL directly.

### 5. Test the full flow

1. **Login**: Enter server URL, your QuickDrop email/password, and a device name. The app calls `POST /api/mobile/register-device` and stores the bearer token in the iOS Keychain.
2. **Sync**: Tap "Sync Now" on the Sync tab. Watch the progress bar as it enumerates your photo library, uploads new files, and verifies each one. You can **pause** or **cancel** the sync mid-operation.
3. **Verify on the web UI**: Open QuickDrop in a browser, expand **Media** in the sidebar — you should see the device folder with date-organized subfolders containing your uploaded photos/videos.
4. **Cleanup**: Switch to the Cleanup tab. Verified items appear with a green shield. Select items and tap "Delete from Device" — they move to the iPhone's Recently Deleted album (recoverable for 30 days).
5. **Background sync**: Lock the phone or switch to another app. The `BGProcessingTask` will fire periodically (iOS controls the exact timing, typically when the device is on Wi-Fi and charging). You'll receive a notification when background sync completes.
6. **Wi-Fi Only**: Toggle "Wi-Fi Only" in Settings and switch to cellular — the Sync tab will show a warning and disable the Sync button until Wi-Fi reconnects.

### 6. Debug background tasks (optional)

You can force-trigger a background task from Xcode's debugger while the app is running:

```
e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"com.quickdrop.ios.sync"]
```

Paste this into the Xcode **LLDB console** (Debug → Debug Workflow → Pause, then type in the console) while the app is backgrounded.

### Troubleshooting

| Issue | Fix |
|---|---|
| "Untrusted Developer" on launch | Trust the certificate in Settings → General → VPN & Device Management |
| "Photo library access denied" | Go to Settings → QuickDrop → Photos → change to Full Access |
| "Network error" on sync | Verify the server URL is reachable from the phone (`curl` from another terminal on the same network) |
| Signed URL upload fails | Check that the server's clock is in sync (signed URLs are time-sensitive) |
| Background sync never fires | iOS throttles BG tasks aggressively; ensure Wi-Fi is connected and try the LLDB simulate command above |
| "Wi-Fi required" error | Disable "Wi-Fi Only" in Settings or connect to a Wi-Fi network |

### User-Agent header

All API requests include a `User-Agent` header in the format `QuickDrop-iOS/<version> (build <build>)` (e.g. `QuickDrop-iOS/1.0.0 (build 1)`). The backend can use this to track client versions and diagnose issues.
