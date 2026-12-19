# CupThread Feedback SDK

Native SwiftUI surfaces for feedback, feature requests, roadmaps, and changelogs — powered by [CupThread.com](https://cupthread.com).

A complete client and ready-made views provide a feedback loop for Apple apps (iOS 17+, macOS 14+, visionOS 1+, tvOS 17+): structured feedback with attachments, votable feature requests, a kanban roadmap, and a "What's New" changelog — themed and feature-gated from the CupThread developer console without shipping a new app version.

## Essentials

- <doc:GettingStarted>
- <doc:CustomizingAppearance>

## Presenting surfaces

- <doc:PresentingFeedbackComposer>
- <doc:PresentingFeatureRequests>
- <doc:PresentingTheRoadmap>
- <doc:PresentingWhatsNew>
- <doc:PresentingTheChangelogOverlay>

## Core types

- ``FeedbackClient``: The HTTP client that talks to the CupThread API.
- ``FeedbackClient/sdkVersion``: The semantic version string reported in metadata and headers.
- ``FeedbackClientConfiguration``: Base URL, app key, and reported platform.
- ``UserTokenStore``: Stable anonymous token, scoped per app key, that links votes and requests to a device.

## Feedback

- ``FeedbackDraft``: A feedback draft before submission.
- ``FeedbackAttachment``: An uploaded file attached to a draft.
- ``FeedbackSubmissionResult``: The server's response to a submission.
- ``FeedbackComposerView``: Ready-made feedback form.

## Feature requests & roadmap

- ``FeatureRequestItem``: A public feature request.
- ``RecentCommenter``: A commenter on a feature request.
- ``FeatureRequestDraft``: A new feature request before submission.
- ``ListFeatureRequestsResult``: Paginated list response.
- ``FeatureRequestSubmissionResult``: Response to a new request.
- ``VoteResult``: Response to casting or removing a vote.
- ``FeatureRequestsView``: Browse, search, and vote on requests.
- ``RoadmapBoardView``: Kanban board grouped by public columns.

## Comments & @replies

Comment creation is signed-in-only on the CupThread API — create the client with an ``FeedbackClient/init(configuration:session:turnstileTokenProvider:authenticationProvider:userAttributesSigner:)`` provider so signed-in users can contribute.

- ``FeatureRequestComment``: A public comment on a feature request.
- ``ListCommentsResult``: One cursor-paged batch of comments. ``ListCommentsResult/total`` is the visible thread size, not the page length.
- ``CommentDraft``: A new comment before submission.
- ``CommentsView``: Flat comment thread with @author replies and a deliberate signed-out state. The thread loads every page.
- ``FeedbackClient/fetchComments(featureRequestId:maxPages:appKey:)``, ``FeedbackClient/fetchComments(featureRequestId:limit:cursor:appKey:)``, ``FeedbackClient/postComment(featureRequestId:draft:userToken:)``

## User profiles

- ``UserProfile``: A public developer or user profile.
- ``PublicUserProfileResponse``: User profile with public apps and comments.
- ``PublicAppSummary``: Summary of a public app.
- ``PublicUserProfileApp``: The corrected component name for an app in a profile's `publicApps` array.
- ``UserProfileComment``: Recent public comment on a profile.
- ``UserProfileView``: Public user profile page.
- ``FeedbackClient/fetchUserProfile(userId:)``

## Changelog & "What's New"

- ``ChangelogEntry``: A published changelog entry.
- ``ListChangelogResult``: One cursor-paged batch of changelog entries.
- ``ChangelogLinkedRequest``: A feature request that shipped with an entry.
- ``WhatsNewView``: The "What's New" changelog surface.
- ``ChangelogOverlayView``: Modal latest-changelog sheet.
- `changelogOverlay(client:isPresented:autoMarkSeen:)`: SwiftUI modifier for the overlay.
- ``FeedbackClient/presentLatestChangelog(onlyIfUnseen:)``: Programmatic overlay presentation.
- ``FeedbackClient/prepareChangelogOverlay(onlyIfUnseen:)``: Fetch overlay data without presenting.
- ``FeedbackClient/hasSeenChangelog(version:)``, ``FeedbackClient/markChangelogSeen(version:)``, ``FeedbackClient/markChangelogSeen(id:versionLabel:)``
- ``FeedbackClient/fetchChangelog(maxPages:)``, ``FeedbackClient/fetchChangelog(limit:cursor:)``, ``FeedbackClient/subscribeToChangelog(email:userToken:turnstileToken:)``, ``FeedbackClient/unsubscribeFromChangelog(token:)``
- ``FeedbackClient/unsubscribeFromWeeklyDigest(token:)``: Complete the RFC 8058 one-click unsubscribe from a weekly digest email.

## Appearance & feature flags

- ``SdkAppearance``: Theme, feature flags, and overlay copy from the console.
- ``SdkTheme``: Named theme presets.
- ``SdkFeatures``: Per-surface visibility switches.
- ``SdkFeature``: The surface a flag controls.
- ``ChangelogOverlayConfig``: Console-configured overlay copy.
- ``CupThreadTheme``: Container view that applies the console theme.

## Support

- ``FeedbackPlatform``: Platforms the backend distinguishes.
- ``PublicAppConfig``: The app's public configuration.
- ``BoardColumn``: A roadmap board column.
- ``AppVersion``: A released or planned app version.
- ``FeedbackClientError``: Errors thrown by ``FeedbackClient``.

## Public image delivery

Public image assets (such as app icons and avatars) are delivered from `GET /api/v1/files/{key}`. Requests can include an optional documented thumbnail width hint, returning a WebP thumbnail or original image with a 5-minute cache lifetime:

- ``PublicImageThumbnailWidth``: Supported square thumbnail width hints (`16`, `32`, `36`, `56`, `64`, `72`, `80`, `112`, `128`, or `160`).
- ``publicImageThumbnailURL(for:width:)-(_,PublicImageThumbnailWidth?)`` (or with a raw ``publicImageThumbnailURL(for:width:)-(_,Int?)``): Construct or update a thumbnail URL with an optional width hint query parameter while preserving path and query string as opaque URLs, and original-image fallback.

SDK views consult ``FeedbackClient/fetchResourceProtection()`` before showing optional managed images. When the availability endpoint reports `optionalImagesDisabled`, they render a local placeholder and do not issue an image request. A temporary image outage answers HTTP 503 with `Cache-Control: no-store` and `Retry-After`; the loader treats it as retryable unavailability, keeps it out of the decoded-image cache, and honors the retry window.

The resolved signal is shared per client so independently presented SDK surfaces cannot bypass an enabled gate on a warm configuration cache. Public ``CommentsView`` and ``UserProfileView`` also resolve it when they are presented without an SDK-managed parent.

## Agentic coding

This SDK is engineered to be **Agentic Coding friendly** for LLMs and AI pair programmers with zero third-party dependencies, clean architecture, and comprehensive DocC documentation. Companion skills, CLI tools, and agent workflows are available at [CupThreadAgenticCoding](https://github.com/CupThread/CupThreadAgenticCoding).
