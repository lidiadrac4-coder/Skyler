# CloudStream in Pandora

## What works, what cannot, and why

A CloudStream plugin (`.cs3`) is a zip containing `classes.dex` — compiled
Kotlin/Android bytecode implementing CloudStream's `MainAPI` /
`SubtitleAPI`. iOS has no ART/Dalvik runtime, and App Store rules forbid
executing downloaded bytecode, so **a `.cs3` plugin can never run inside
Pandora on iOS**. No iOS app can change that; anything claiming otherwise
is faking it.

Pandora therefore supports the parts that genuinely work:

1. **Repository import + plugin management** using the real CloudStream
   formats: `repo.json` (`pluginLists`) → `plugins.json`
   (`name`, `internalName`, `version`, `url`, `status`, `language`,
   `tvTypes`). `cloudstreamrepo://` links are accepted. Plugins can be
   enabled/disabled in Settings → Services → Add CloudStream Plugin.
2. **Streams and subtitles through a bridge you run**: a small server on
   hardware you control (Android device, desktop, home server) that loads
   the actual `.cs3` plugins with a real CloudStream runtime and answers
   Pandora's JSON requests. Streams and subtitles it returns play in
   Pandora like SkyStream/Nuvio results, with headers preserved.

Without a configured bridge, enabled plugins show **Bridge Required** and
contribute no streams. Pandora never downloads or executes `.cs3` code;
the plugin URL from `plugins.json` is passed to the bridge so it can load
the exact plugin enabled in Pandora.

## Bridge protocol

Base URL is entered in Pandora (Settings → Services → CloudStream
Plugins → Bridge). All bodies are JSON.

### `GET {bridge}/health`

```json
{ "ok": true, "name": "My Bridge", "plugins": ["PluginInternalName"] }
```

### `POST {bridge}/streams`

Request:

```json
{
  "plugin": "PluginInternalName",
  "pluginUrl": "https://…/Plugin.cs3",
  "title": "Example Title",
  "year": 2024,
  "tmdbId": 12345,
  "imdbId": "tt1234567",
  "mediaType": "movie",
  "season": null,
  "episode": null
}
```

`mediaType` is `"movie"` or `"tv"`; `season`/`episode` are set for TV.
`year`, `tmdbId`, `imdbId` may be null.

Response:

```json
{
  "streams": [
    {
      "name": "Example · 1080p",
      "url": "https://…/video.m3u8",
      "quality": "1080p",
      "headers": { "Referer": "https://…" },
      "subtitles": [
        { "name": "English", "url": "https://…/en.srt", "headers": {} }
      ]
    }
  ]
}
```

Only `http`/`https` stream and subtitle URLs are accepted.

### `POST {bridge}/subtitles`

Same request body as `/streams`. Response:

```json
{ "subtitles": [ { "name": "Spanish", "url": "https://…/es.vtt", "headers": {} } ] }
```

Pandora merges bridge subtitles into the stream's subtitle tracks.
Note: CloudStream has no standalone subtitle-plugin category — subtitles
are emitted by providers/extractors during link loading — so a bridge
should return them from `/streams` (embedded per stream) and/or
`/subtitles` for the same plugin.

## Security notes

- The bridge runs plugin code; run only plugins you trust, on your own
  network, and do not expose it to the internet without authentication
  in front of it. Pandora sends only title/ID lookup data to the bridge.
- Stream headers returned by the bridge are sent to the stream host,
  exactly as with other plugin sources.

## Ready-made bridges

- **Android device:** CNCVerse Bridge / open-bridge runs CloudStream
  extensions on Android and exposes a Stremio addon manifest
  (`http://127.0.0.1:8080/manifest.json` on that device). Pandora already
  supports Stremio addons, so pointing Pandora at a reachable bridge
  manifest works today with no CloudStream section setup; plugin
  selection then happens in the bridge app.
- **PC/server (no Android):** CloudStream Desktop projects run real
  `.cs3` plugins on Windows/Linux via an embedded JVM sidecar
  (dex2jar + Android stubs + CloudStream's JVM library). A headless
  version of that runtime is the natural executor for the protocol
  above.
- On-device execution inside Pandora would require an embedded
  interpreter (e.g. OpenJDK Zero, as used by Mangayomi forks for Mihon
  extensions) plus DEX translation and a full Android/CloudStream stub
  surface — a multi-month research project, not a feature round. JIT
  routes are not available to sideloaded apps on current iOS hardware.
