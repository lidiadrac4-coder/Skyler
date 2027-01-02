# CloudStream in Pandora — integrated, no bridge

The user-configured CloudStream bridge was removed on
2027-01-02 ("remove the option to configure cloudstream
bridge and integrate it yourself"). There is no bridge URL,
no Save/Test step, and no server to run. This file keeps its
old name only because snapshot pushes cannot delete files.

## Why plugins themselves cannot run

A `.cs3` plugin is Android DEX bytecode (Kotlin `MainAPI`
compiled for ART, linked against the Android framework and
the CloudStream library). iOS has no ART/Dalvik runtime and
no third-party JIT entitlement, so arbitrary `.cs3` files
cannot execute inside Pandora. That will not change.

## What is integrated instead

`CloudStreamEngine.swift` is a native Swift port of the
CloudStream provider/extractor structure, keyed by plugin
`internalName`. Repository import and enable/disable use the
real CloudStream formats (`repo.json` -> `pluginLists` ->
`plugins.json`, `cloudstreamrepo://` links accepted).
Enabling a supported plugin is the only step; extraction
runs from the phone, so IP-bound stream tokens stay valid.

Supported providers in v1:

- **Aggregator plugins** (StreamPlay, Ultima, SuperStream,
  VidSrc, MultiMovies): VidSrc-family TMDB-ID embed chain
  (embed -> rcp -> prorcp -> HLS + caption tracks). Streams
  are labelled with the real source name.
- **AllAnime / AllManga**: AllAnime GraphQL API, English
  sub + dub, wixmp direct links and extractor hosts.
- **Cuevana / Cuevana3**: Spanish site search + embed list,
  feeding the shared extractor library.
- **Subtitle plugins**: OpenSubtitles v3 by TMDB/IMDb ID,
  Spanish first, then English. These subtitles also merge
  into every supported provider's streams. (CloudStream has
  no standalone subtitle-plugin category in practice; subs
  come from providers/extractors during link loading.)

Shared extractor library: StreamWish/HGCloud and
VidHide/FileMoon families (packed-JS unpack), DoodStream,
MixDrop, StreamTape, Voe, VidStack, Mp4Upload, OkRu,
SibNet, PixelDrain.

Not ported: MegaCloud/Rabbitstream/Vidplay (encrypted
sources with rotating keys), AnimePahe/Kwik (DDoS-Guard),
and every other provider. Unsupported plugins are labelled
**Not Supported Yet** in Services and yield no streams;
supported plugins are labelled **Integrated**. Nothing is
faked: a plugin either produces real streams/subtitles
through the integrated engine or it is labelled unsupported.

CloudStream streams are manual search/play only (not in
Auto Mode ranking) and downloads are not available for them
yet; tapping one in download mode says so.
