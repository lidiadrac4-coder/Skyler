# Luna Privacy Policy

Effective date: August 17, 2026

Luna is designed to run locally on your device. Luna does not operate a user account system, analytics backend, advertising network, or server-side tracking service. A small optional auxiliary backend (described under "Auxiliary Backend, AI Research, And Share Links" below) exists only for AI research requests and short-lived internet share links, and catalogue filtering workers are described under "Third-Party Services".

## Data Luna Does Not Collect

Luna does not collect, sell, rent, or share personal data with the developer.

Luna does not collect:

- Your name, email address, phone number, or contacts.
- Precise location.
- Advertising identifiers.
- Analytics events.
- Crash logs sent to a developer-controlled server.
- Watch history, library items, notes, ratings, downloads, or progress on a developer-controlled server.

## Data Stored On Your Device

Luna may store app data locally on your device so the app can function. This may include:

- App settings.
- Library, history, bookmarks, ratings, notes, and progress.
- Cached media or image data.
- Locally saved logs that you can choose to export.
- Authentication tokens for third-party services you choose to connect.

This data is stored by the app on your device and is not sent to the developer. If you enable Cloud Sync in a supported build, selected app data may be stored in your personal OneDrive account. To reproduce your setup on another device, the private cloud payload may include installed-source code and configuration, provider settings, capability-bearing add-on URLs. Cloud Sync excludes downloaded media, caches, logs, temporary files, cloud-provider login tokens, ephemeral playback URLs, and session cookies.

If you enable Face ID for a PIN-protected profile, authentication is performed by the operating system. Luna receives only the authentication result and does not receive or store biometric data.

Cloud Sync is optional and starts off on every device. You must turn on a provider on each device that you want to join sync. Turning a provider off stops that device from reading or writing cloud data without deleting either its local copy or the existing remote copy; remote data is removed only when you separately choose Delete Cloud Data. Luna is not responsible for availability, restrictions, data loss, account action, or other issues affecting your chosen cloud service. Use Cloud Sync at your own risk. OneDrive and Microsoft are trademarks of their respective owners and are not affiliated with Luna.

## Third-Party Services

Luna can connect to third-party services only when you choose to use them. These may include media metadata providers (TMDB and AniList) and external source modules.

When you connect or use a third-party service, your device communicates directly with that service. The service may receive information necessary to complete your request, such as search terms, source requests, authentication tokens, watch progress, ratings, or other data you explicitly sync.

Browsing and searching also use catalogue filtering workers (TMDB-S / MyDubList-S, hosted on Cloudflare Workers). The app sends your browsing/search preferences and search titles to these workers, which apply language, genre, year, rating and similar filtering against TMDB/AniList metadata and return the filtered catalogue. TMDB metadata is otherwise obtained directly from TMDB, anime eligibility is checked against MyDubList, and AniWeeb is used only for per-episode detail-page labels.

Third-party services are governed by their own privacy policies and terms. Luna does not control how those services process data.

If you configure a Stremio add-on on your local network, Luna connects only to the address you supplied and to media under that configured origin. Luna does not use this permission to discover or scan other devices on your network.

## Auxiliary Backend, AI Research, And Share Links

Luna has a small optional server component (the `backend/` Vercel Functions project). It is used only for the features below; it has no user accounts, analytics, or tracking, and the catalogue database/proxy routes that once existed there have been removed.

- **AI research:** When you use AI research (for example Spanish-dub research), the app sends the research prompt to the backend proxy (`/api/ai-research/...`), which forwards it to Google Gemini or OpenAI using server-side credentials and returns the answer. The prompt can contain the title and metadata being researched. Do not put personal information in research prompts. The proxy enforces size limits and per-IP rate limiting; the AI providers process the prompt under their own privacy policies.
- **Internet share links:** If you configure a backend URL in Settings and create a share link, a completed download (up to 95 MiB) is uploaded to Vercel Blob storage, or a direct/HLS stream is proxied through the backend using an encrypted capability link. Anyone who has the link can open it without Luna, so treat share links as public. Uploaded files and stream links expire after one day. Only create share links for content you are willing to make available to anyone with the link.

## Downloads And Offline Content

Downloaded media content is stored locally on your device. Luna does not upload downloaded content to the developer.

## Logs

Luna may create local diagnostic logs to help troubleshoot app behavior. Logs remain on your device unless you choose to export or share them.

Logs are intended to redact sensitive values such as cookies, tokens, and private headers, but you should review exported logs before sharing them.

## Children's Privacy

Luna does not knowingly collect personal data from children.

## Changes To This Policy

This policy may be updated when Luna changes how it handles data. The effective date at the top of this page will be updated when changes are made.

## Contact

For privacy questions, contact the developer through the Luna project repository:

https://github.com/lidiadrac4-coder/Skyler
