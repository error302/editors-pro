# Editors Pro — Social Integrations

**Last updated** 6 December 2026
**Scope** App-to-app sharing of completed exports.
**Explicit non-goal** Editors Pro does not publish to any social platform on the
user's behalf, does not hold platform API tokens, and does not claim that an
opened share sheet equals a post.

## Current contract

Dart: `lib/core/services/social_share_service.dart`
Kotlin: `android/app/src/main/kotlin/com/editorspro/editors_pro/SocialShareIntegration.kt`
Channel: `com.editorspro/social_share`

### Targets

| Target | Android package(s) | Mode |
| --- | --- | --- |
| YouTube | `com.google.android.youtube` | Explicit `ACTION_SEND` |
| TikTok | `com.zhiliaoapp.musically`, `com.ss.android.ugc.trill` | Explicit `ACTION_SEND` |
| Instagram | `com.instagram.android` | Explicit `ACTION_SEND` |
| Facebook | `com.facebook.katana` | Explicit `ACTION_SEND` |
| X | `com.twitter.android` | Explicit `ACTION_SEND` |
| More | system chooser | `Intent.createChooser` |

The caller cannot supply an arbitrary package or component. The Kotlin side
resolves the fixed allowlist and rejects unsupported targets.

### Flow

1. The user selects a **completed** export (never a file still encoding).
2. Dart validates: path non-empty, regular file, size > 0, video extension.
3. Android revalidates, then copies the file to the app's private cache:
   - creates `cache/social_share` with a canonical-path check,
   - writes a temp `.part` file with `fd.sync()`,
   - verifies copied bytes, source size, and modification time are unchanged,
   - renames to a UUID-named final cache file.
4. Android obtains a `FileProvider` URI
   (`${packageName}.social_share.files`) and launches `ACTION_SEND` with
   `FLAG_GRANT_READ_URI_PERMISSION` and clip data.
5. Result is `handoff_started`, `dismissed`, or `unknown`.

`handoff_started` means another app was opened. It is **not** an upload,
publication, or moderation result.

### Failure handling

| Error | Meaning |
| --- | --- |
| `INVALID_SHARE` | Missing/unsupported file or target |
| `INVALID_VIDEO` | Missing, empty, unreadable, or unsupported extension |
| `SHARE_CACHE_UNAVAILABLE` | Private cache directory could not be prepared |
| `EXPORT_CHANGED` | Export file changed while staging |
| `SHARE_COPY_FAILED` | Could not finalize the private copy |
| `APP_UNAVAILABLE` | Target app cannot receive the video |
| `ACTIVITY_UNAVAILABLE` | App is finishing/destroyed |
| `SHARE_FAILED` | Other failure |

Only the unique cache copy created by the attempt is deleted on failure. The
source export is never deleted.

## Platform policy notes

- **TikTok** requires its own upload flow/consent; generic `ACTION_SEND` merely
  opens the app and leaves publishing to the user. Do not present it as an API
  integration.
- **YouTube** uploads require the user to complete the flow in the YouTube app
  or a properly authorized Data API integration. Editors Pro currently does the
  former.
- **Instagram/Facebook/X** also require the user to finish posting in the
  receiving app.
- Confirm current platform requirements before making any store claim. Policies
  and APIs change.

## Security and privacy

- No platform credentials are stored.
- Captions are user-supplied text only; they are not logged.
- The cache copy is app-private and passed by content URI with a temporary read
  grant.
- Fixed package allowlist prevents intent redirection to arbitrary components.
- Cache copies may remain until Android clears the app cache; a future cleanup
  task should age out unused `social_share` files.

## What would be required for direct publishing (not implemented)

1. Owner authorization and platform developer accounts/app review.
2. OAuth with secure token storage, refresh, revocation, and redaction.
3. Per-platform upload APIs, chunking, retry, and rate-limit handling.
4. Draft/visibility/audience controls and explicit confirmation.
5. Moderation/policy disclosures and audit logging without storing media or
   tokens in logs.
6. Tests with mocked transport; live tests only with owner-approved accounts,
   cost, and synthetic media.

None of the above exists today. Do not add UI implying it does.

## Testing

Current coverage is unit/widget level for path validation and outcomes, plus
Kotlin logic by inspection. A device check should verify:

- availability detection for installed/uninstalled apps,
- chooser fallback,
- large export staging without ANR,
- receiver reading after `startActivity` returns,
- cleanup after process death.
